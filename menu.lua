print('[MODMENU] v45 start')
local TRACE_PATH = "/sdcard/Android/data/com.yottagames.hdfy/files/trace.log"
local traceF = nil
-- Логирует сырые данные (трассировка).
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

-- VIP: отправка статуса по TCP на ПК (10.0.2.2:8765)
TCP_KEYS = { vip = true, buffs = true, resources = true, building = true, building_1 = true, building_2 = true, investment = true,
             clan_invest = true, clan_assist = true, clan_help = true, clan_gifts = true,
             criminal = true, mining = true, train = true, plantation = true,
             plantation_steal = true, plantation_sell = true,
             island_like = true, login = true, ready = true, daily_rewards = true, timing_reward = true, black_market = true, sign = true, prison = true, city_buff = true, city_buff_shield = true, city_buff_robbery = true, gems = true, active_skills = true, gather_return = true, misc = true, street_fight = true, lighthouse = true, carmod_lottery = true }   -- статусы этих функций идут только по TCP
TCP_LAST = TCP_LAST or {}
local okFfi, ffi = pcall(require, "ffi")
TCP_HOST, TCP_PORT = TCP_HOST or "10.0.2.2", TCP_PORT or 8765
if okFfi and ffi then
  pcall(function()
    ffi.cdef[[
      int socket(int domain, int type, int protocol);
      int connect(int fd, const void *addr, unsigned int addrlen);
      int send(int fd, const void *buf, unsigned int len, int flags);
      int close(int fd);
      int fcntl(int fd, int cmd, ...);
      int select(int nfds, void *rfds, void *wfds, void *efds, void *tv);
      unsigned short htons(unsigned short v);
      unsigned int inet_addr(const char *cp);
      int *__errno_location(void);
      int write(int fd, const void *buf, unsigned int count);
    ]]
  end)
end

-- отправляет строку на ПК; неблокирующий connect + select(0.2s)
-- ==== UDP: отправка статусов и приём команд (без блокировки) ====
if okFfi and ffi then
  pcall(ffi.cdef, [[
    int socket(int domain, int type, int protocol);
    long sendto(int sockfd, const void *buf, unsigned long len, int flags,
                const void *dest_addr, unsigned int addrlen);
    long recvfrom(int sockfd, void *buf, unsigned long len, int flags,
                  void *src_addr, unsigned int *addrlen);
    int close(int fd);
    unsigned short htons(unsigned short hostshort);
    unsigned int inet_addr(const char *cp);
  ]])
end

UDP_STATE = UDP_STATE or { fd = -1 }

-- Отправка датаграммы (не блокирует)
function udpSend(txt)
  if not (okFfi and ffi) then return false end
  local ok = pcall(function()
    local st = UDP_STATE
    if not st.fd or st.fd < 0 then
      st.fd = ffi.C.socket(2, 2, 0)          -- AF_INET, SOCK_DGRAM
      if not st.fd or st.fd < 0 then return end
    end
    local addr = ffi.new("char[16]")
    ffi.cast("uint16_t*", addr)[0] = 2
    ffi.cast("uint16_t*", addr + 2)[0] = ffi.C.htons(TCP_PORT)
    ffi.cast("uint32_t*", addr + 4)[0] = ffi.C.inet_addr(TCP_HOST)
    ffi.C.sendto(st.fd, txt, #txt, 0, addr, 16)
  end)
  return ok
end

-- Приём ответа (MSG_DONTWAIT — не ждёт)
function udpPoll()
  if not (okFfi and ffi) then return end
  local st = UDP_STATE
  if not st.fd or st.fd < 0 then return end
  pcall(function()
    local buf = ffi.new("char[8192]")
    local n = ffi.C.recvfrom(st.fd, buf, 8192, 0x40, nil, nil)
    if n and n > 0 then
      UDP_DBG = 'n=' .. tostring(n)
      pcall(applyServerReply, ffi.string(buf, n))
    elseif (Time.time - (UDP_LASTLOG or 0)) > 5 then
      UDP_LASTLOG = Time.time
      log('UDP poll: n=' .. tostring(n) .. ' fd=' .. tostring(st.fd))
    end
  end)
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
FORMATION_EMPTY = FORMATION_EMPTY or {}   -- [form]=true: состав пуст, больше не ждём
local criminalSentCount = 0
local criminalPending = nil
local criminalWaiting = false
local formationWaitAt = nil
local criminalLastSentAt = nil
CRIMINAL_REARM = CRIMINAL_REARM or { pending = false, free = nil }
local findPending = nil
local sendCriminalMarch
local gatherNextAt = nil
local miningSentCount = 0
MINING_SENT = MINING_SENT or {}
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

-- Останавливает добычу
local function stopMining(reason, isError)
  log('STOPMINING CALLED: ' .. tostring(reason))
  miningBlocked = true
  if isError then
    saveStatus('mining', false, reason, 'error')
  elseif miningSentCount > 0 then
    local lines = { 'выполнено: отправлено ' .. tostring(miningSentCount) }
    for _, p in ipairs(MINING_SENT) do
      table.insert(lines, '  ' .. tostring(p.name) .. ' ур.' .. tostring(p.level)
        .. ' (' .. tostring(p.x) .. ', ' .. tostring(p.y) .. ')')
    end
    if reason and #reason > 0 then table.insert(lines, 'причина остановки: ' .. reason) end
    saveStatus('mining', true, table.concat(lines, '\n'), 'success')
  else
    saveStatus('mining', true, 'выполнено: ' .. reason, 'success')
  end
  log('MINING: stop (' .. tostring(reason) .. ') blocked=' .. tostring(miningBlocked))
end
local miningPrevType = nil
local miningPrevLevel = nil
local RES_NAMES = { [0] = "Карго", [1] = "Металл", [2] = "Аммуниция", [3] = "Денежный центр", [10] = "Золото" }
-- Возвращает имя ресурса.
local function resName(tp) return RES_NAMES[tonumber(tp)] or ("тип " .. tostring(tp)) end
local pickGatherArmyGame
local gatherAwaitPoint = nil
gatherSentPts = gatherSentPts or {}
GATHER_DUP_TTL = 60
local gatherWinAt = nil
local gatherWinPos = nil
local sendGatherMarch

local BOT_FLAG = "/sdcard/Android/data/com.yottagames.hdfy/files/bot_on"
local lastBotCheck = 0
local botFlagState = nil

-- Состояние, полученное от бота по TCP (старт/стоп)
TCP_STATE = TCP_STATE or { seen = false, on = false }

local SETTINGS_PATH = "/sdcard/Android/data/com.yottagames.hdfy/files/mod_settings.json"

-- Применяет ответ бота: bot_on и настройки
function applyServerReply(resp)
  if type(resp) ~= "string" or #resp == 0 then return end
  if resp:find('"bot_on":null', 1, true) then
    TCP_STATE.seen = false
  else
    TCP_STATE.seen = true
    TCP_STATE.on = resp:find('"bot_on":true', 1, true) ~= nil
  end
  local si = resp:find('"settings":{', 1, true)
  if not si then log('UDP: no settings in reply (' .. tostring(#resp) .. ')') end
  if si then
    local j = resp:find('{', si, true)
    if j then
      local depth, k = 0, j
      while k <= #resp do
        local c = resp:sub(k, k)
        if c == '{' then
          depth = depth + 1
        elseif c == '}' then
          depth = depth - 1
          if depth == 0 then
            local obj = resp:sub(j, k)
            local f = io.open(SETTINGS_PATH, "wb")
            if f then f:write(obj); f:close(); log('UDP: settings saved ' .. tostring(#obj))
            else log('UDP: settings open failed') end
            break
          end
        end
        k = k + 1
      end
    end
  end
end

-- Проверяет наличие файла bot_on (бот включён).
local function botFlagExists()
  if TCP_STATE.seen then return TCP_STATE.on and true or false end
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
  -- запасной источник: глобальный id игрока (xyd.Global.playerID)
  if not pid then
    pcall(function()
      local g = xyd.Global and xyd.Global.playerID
      if g then
        local n = tonumber(g)
        if n and n > 0 then pid = n end
      end
    end)
  end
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

-- Проверяет trial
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

-- Читает настройки
local function readSettings()
  local f = io.open(SETTINGS_FLAG, "rb")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  if not text or #text == 0 then return nil end
  -- Выбирает элемент из списка.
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
  local lang = text:match('"lang"%s*:%s*"(%a+)"') or 'ru'
  local miningType = tonumber(text:match('"mining_type"%s*:%s*(%d+)'))
  local miningLevel = tonumber(text:match('"mining_level"%s*:%s*(%d+)'))
  local trainFlag = pick("train")
  local trainCfg = {}
  for _, bid in ipairs({ 16, 17, 18, 19 }) do
    trainCfg[bid] = {
      enabled = pick("train_b" .. bid .. "_enabled") or false,
      level = tonumber(text:match('"train_b' .. bid .. '_level"%s*:%s*(%d+)')) or 1,
      num = tonumber(text:match('"train_b' .. bid .. '_num"%s*:%s*(%d+)')) or 100,
    }
  end
  local pb = {}
  for id in text:gmatch('"plantation_buy_(%d+)"%s*:%s*true') do
    table.insert(pb, tonumber(id))
  end
  local lang2 = text:match('"lang"%s*:%s*"(%a+)"') or 'ru'
  local islandLikeIds = {}
  for i = 1, 4 do
    local idv = tonumber(text:match('"island_like_id_' .. i .. '"%s*:%s*"?(%d+)'))
    local chk = pick("island_like_chk_" .. i)
    if idv and chk then table.insert(islandLikeIds, idv) end
  end
  return { resources = pick("resources"), attack = pick("attack"),
           plantation = pick("plantation"), plantation_sell = pick("plantation_sell"),
           plantation_steal = pick("plantation_steal"), plantation_buy = pb,
           island_like = pick("island_like"),
           daily_rewards = pick("daily_rewards"),
           timing_reward = pick("timing_reward"),
           black_market = pick("black_market"),
           black_market_type = tonumber(text:match('"black_market_type"%s*:%s*(%d+)')) or 1,
           island_like_mode = (text:match('"island_like_mode"%s*:%s*"(%a+)"') or 'rank'),
           island_like_ids = islandLikeIds,
           criminal = pick("criminal"), criminal_mode = mode, criminal_level = lvl,
           criminal_merc_type = mercType, criminal_formation = formation,
           criminal_attack_limit = attackLimit,
           criminal_use_energy_items = useEnergy,
           mining = pick("mining"), mining_type = miningType, mining_level = miningLevel,
           train = trainFlag, train_cfg = trainCfg, lang = lang,
           building = pick("building"),
           building_mode = (text:match('"building_mode"%s*:%s*"(%a+)"') or 'all'),
           building_villa_target = tonumber(text:match('"building_villa_target"%s*:%s*(%d+)')) or 5,
           building_second_builder = pick("building_second_builder"),
           investment = pick("investment"),
           investment_type = tonumber(text:match('"investment_type"%s*:%s*(%d+)')) or 2,
           buffs = pick("buffs"),
           clan = pick("clan"),
           clan_invest = pick("clan_invest"), clan_gold = pick("clan_gold"),
           clan_assist = pick("clan_assist"),
           clan_help = pick("clan_help"), clan_gifts = pick("clan_gifts"),
           clan_assist_gold = pick("clan_assist_gold"),
           vip = pick("vip"),
           rewards = pick("rewards"),
           sign = pick("sign"),
           prison = pick("prison"),
           prison_difficulty = tonumber(text:match('"prison_difficulty"%s*:%s*(%d+)')) or 1,
           prison_formation = tonumber(text:match('"prison_formation"%s*:%s*(%d+)')) or 0,
           prison_sweep = pick("prison_sweep"),
           vip_auto_renew = pick("vip_auto_renew"), vip_daily_sign = pick("vip_daily_sign"),
           boost_cargo = pick("boost_cargo"), boost_cash = pick("boost_cash"),
           boost_ammo = pick("boost_ammo"), boost_metal = pick("boost_metal"),
           city_buff = pick("city_buff"),
           city_buff_production = pick("city_buff_production"),
           city_buff_shield = pick("city_buff_shield"),
           city_buff_robbery = pick("city_buff_robbery"),
           gems = pick("gems"),
           gems_color = (text:match('"gems_color"%s*:%s*"(%a+)"') or 'grey'),
           gems_name = (text:match('"gems_name"%s*:%s*"([%w_]+)"') or 'random'),
           active_skills = pick("active_skills"),
           active_skills_list = (text:match('"active_skills_list"%s*:%s*"([%d,]*)"') or ''),
  carmod_lottery = pick("carmod_lottery"),
           boost_chips = pick("boost_chips"), boost_civi = pick("boost_civi"),
           temporary_events = pick("temporary_events"),
           street_fight = pick("street_fight"),
           street_fight_auto = pick("street_fight_auto"),
           street_fight_attack_weaker = pick("street_fight_attack_weaker"),
           lighthouse = pick("lighthouse"),
           lighthouse_map = tonumber(text:match('"lighthouse_map"%s*:%s*(%d+)')) or 1 }
end

local STATUS_FLAG = "/sdcard/Android/data/com.yottagames.hdfy/files/mod_status.json"
-- ПРАВИЛО: любая функция мода выполняется ТОЛЬКО при наличии файла bot_on.
local criminalMarchAt = nil
local statusTable = {}
local statusUid = nil

saveStatus = function(key, ok, text, state, extra)
  local st = state or (ok and "success" or "error")
  local pid = currentPlayerId()
  if TCP_KEYS[key] then
    -- VIP/усиления: только TCP, без файла и adb
    TCP_LAST[key] = { ok = ok and true or false, text = tostring(text or ""),
                      state = tostring(st), ts = os.time() }
    local txt = tostring(text or "")
    txt = txt:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n'):gsub('\r', '\\r'):gsub('\t', '\\t')
    local extraTxt = ''
    if extra then
      for ek, ev in pairs(extra) do
        if type(ev) == 'number' then
          extraTxt = extraTxt .. string.format(',"%s":%d', tostring(ek), math.floor(ev))
        elseif type(ev) == 'boolean' then
          extraTxt = extraTxt .. string.format(',"%s":%s', tostring(ek), ev and 'true' or 'false')
        else
          extraTxt = extraTxt .. string.format(',"%s":"%s"', tostring(ek),
            tostring(ev):gsub('\\', '\\\\'):gsub('"', '\\"'))
        end
      end
    end
    local payload = string.format(
      '{"key":"%s","ok":%s,"text":"%s","ts":%d,"state":"%s","uid":"%s"%s}',
      key, ok and "true" or "false", txt, os.time(), tostring(st), tostring(pid), extraTxt)
    pcall(udpSend, payload)
    return
  end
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
    local txt = tostring(v.text or "")
    txt = txt:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n'):gsub('\r', '\\r'):gsub('\t', '\\t')
    table.insert(parts, string.format('"%s":{"ok":%s,"text":"%s","ts":%d,"state":"%s","uid":"%s"}',
      k, v.ok and "true" or "false", txt, v.ts, tostring(v.state or "idle"),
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



-- Выводит в лог содержимое запроса.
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

-- Выводит в лог следующий ответ обработчика.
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

-- Выводит в лог перехваченный вызов.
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


-- Пропускает обучающие окна (гайды).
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

-- Собирает выполненную работу/ресурсы.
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

-- Готова ли игра (загружены данные).
local function gameReady()
  local ok = false
  pcall(function()
    if xyd.Global and (tonumber(xyd.Global.kingdomID) or 0) > 0 then
      ok = true
    end
  end)
  if not ok then
    GAME_READY.at = nil
    if not GAME_READY.logged then
      GAME_READY.logged = true
      log('NOT READY: global=' .. tostring(xyd.Global) .. ' kid=' .. tostring(xyd.Global and xyd.Global.kingdomID)
        .. ' pos=' .. tostring(xyd.Global and xyd.Global.playerPos))
    end
    return false
  end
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

-- Выполняет сбор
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
      RES_TEXT = T('status.collect.nothing')
      saveStatus('resources', true, RES_TEXT, 'success')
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
      RES_TEXT = T('status.collect.done', tostring(total))
      saveStatus('resources', true, RES_TEXT, 'success')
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

-- Отправляет марш to
local function sendMarchTo(x, y, resID, resNum)
  local ok, err = pcall(function()
    local weight = 1
    pcall(function() local gt = tonumber(xyd.tables.gather:getType(resID)); local wm = {[0]=1,[1]=24,[2]=6,[3]=1}; weight = wm[gt] or tonumber(xyd.tables.misc:getResourceWeight(gt)) or 1 end)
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




-- Обработчик события поиск монстра
local function onFindMonster(event)
  -- цель для цикла криминала
  if findPending then
    local p = event and event.params
    if findPending.kind == 'gather' then
      if miningBlocked then
        findPending = nil
        log('GATHER: late find result ignored (mining blocked)')
        return
      end
      local has = p and p.has_result
      local x, y = nil, nil
      pcall(function() x = p.x end)
      pcall(function() y = p.y end)
      findPending = nil
      log('GATHER find result: has=' .. tostring(has) .. ' x=' .. tostring(x) .. ' y=' .. tostring(y))
      if has and x and y then
        GATHER_LEVEL = nil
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
        local gl = GATHER_LAST
        if gl and (gl.level or 0) > 1 then
          log('GATHER: no point at lv ' .. tostring(gl.level) .. ' -> lower')
          saveStatus('mining', true,
            T('status.mining.searching', resName(gl.rtype), tostring(gl.level - 1)), 'running')
          doGatherRes(gl.rtype, gl.level - 1)
        else
          log('GATHER: has=false -> stop')
          local rng = (gl and gl.startLevel and gl.startLevel > 1)
            and ('1-' .. tostring(gl.startLevel)) or '1'
          local rn = resName(gl and gl.rtype or 0)
          stopMining(T('status.mining.no_point', rn, rng), true)
        end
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
      saveStatus('criminal', false, T('status.criminal.none'), 'error')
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
-- Возвращает имя события по его id.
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

-- Выводит в лог сообщение сервера.
local function dumpMsg(msg)
  if not msg then return '' end
  local parts = {}
  local keys = { 'x', 'y', 'to_x', 'to_y', 'point_type', 'extra_id', 'ignore_num',
                 'building_id', 'monster_id', 'monsterID', 'march_type', 'army_num', 'table_id',
                 'has_result', 'point_id', 'to_map_id', 'map_id', 'map_type', 'level',
                 'district_id', 'seed_id', 'pos', 'index', 'garden_id', 'member_id',
                 'count', 'id', 'uid', 'shop_id', 'num', 'buy_num', 'item_id', 'amount' }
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
-- Проверяет combat армию
local function isCombatArmy(id)
  local p4 = string.sub(tostring(id), 1, 4)
  return ARMY_ALLOWED[p4] == true
end

-- Отправляет атаку прямой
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
    saveStatus('criminal', true, T('status.criminal.marching'), 'running')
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

-- Отправляет default атаку
local function sendDefaultAttack(x, y, monsterID, streetkingID)
  local sent = false
  local ok, err = pcall(function()
    local tili, need = 0, 0
    pcall(function() tili = playerModel():getTili() end)
    pcall(function() need = xyd.tables.monster:getUsedPower(monsterID or 0) end)
    if need and need > 0 and tili < need then
      saveStatus('criminal', true, T('status.criminal.no_energy', tostring(tili), tostring(need)), 'success')
      log('ATK-DEF: low energy ' .. tostring(tili) .. '/' .. tostring(need))
      return
    end

    local army, total = buildDefaultArmy()
    if #army == 0 then
      status('ATK-DEF: no troops')
      log('ATK-DEF: свободных войск нет')
      saveStatus('criminal', false, T('status.criminal.no_troops'), 'error')
      return
    end

    local msg = messages_pb.march_to_monster_req()
    msg.to_x = x
    msg.to_y = y
    if streetkingID and streetkingID ~= 0 then msg.streetking_id = streetkingID end
    local ids = {}
    for _, it in ipairs(army) do
      local a = messages_pb.army_info()
      a.table_id = it.id
      a.army_num = it.num
      table.insert(msg.army_list, a)
      table.insert(ids, tostring(it.id) .. 'x' .. tostring(it.num))
    end
    log('ATK-DEF: x=' .. tostring(x) .. ' y=' .. tostring(y) .. ' total=' .. tostring(total)
        .. ' sk=' .. tostring(streetkingID) .. ' [' .. table.concat(ids, ',') .. ']')
    xyd.Backend.get():request(xyd.mid.MARCH_TO_MONSTER, msg)
    sent = true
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
  return sent
end

-- Отправляет formation атаку
local function sendFormationAttack(x, y, monsterID, fid, streetkingID)
  local sent = false
  local ok, err = pcall(function()
    local tili, need = 0, 0
    pcall(function() tili = playerModel():getTili() end)
    pcall(function() need = xyd.tables.monster:getUsedPower(monsterID or 0) end)
    if need and need > 0 and tili < need then
      saveStatus('criminal', true, T('status.criminal.no_energy', tostring(tili), tostring(need)), 'success')
      log('ATK-F1: low energy ' .. tostring(tili) .. '/' .. tostring(need))
      return
    end

    local army, total = buildFormationArmy(fid or 1)
    if #army == 0 then
      status('ATK-F1: no troops')
      log('ATK-F1: пусто — свободных войск из формирования 1 нет')
      saveStatus('criminal', false, T('status.criminal.no_troops_f1'), 'error')
      return
    end

    local msg = messages_pb.march_to_monster_req()
    msg.to_x = x
    msg.to_y = y
    if streetkingID and streetkingID ~= 0 then msg.streetking_id = streetkingID end
    local ids = {}
    for _, it in ipairs(army) do
      local a = messages_pb.army_info()
      a.table_id = it.id
      a.army_num = it.num
      table.insert(msg.army_list, a)
      table.insert(ids, tostring(it.id) .. 'x' .. tostring(it.num))
    end
    log('ATK-F1: x=' .. tostring(x) .. ' y=' .. tostring(y) .. ' total=' .. tostring(total)
        .. ' sk=' .. tostring(streetkingID) .. ' [' .. table.concat(ids, ',') .. ']')
    xyd.Backend.get():request(xyd.mid.MARCH_TO_MONSTER, msg)
    sent = true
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
  return sent
end

local ATTACK_SCAN_AREAS = {
  {0,0},
  {28,0}, {0,28}, {-28,0}, {0,-28},
  {28,28}, {-28,28}, {28,-28}, {-28,-28}
}
local attackCandidates = {}
local attackAreaIdx = 0

-- Сканирует следующую область карты.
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

-- Выполняет атаку прямой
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

-- Обработчик события поверхность информацию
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
            saveStatus('criminal', false, T('status.criminal.none'), 'error')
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

-- Пишет запись в network_log.txt.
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

-- Пишет событие интерфейса в uilog.txt.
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

-- Проверяет notify окно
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

-- Выводит тексты открытого окна.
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







-- ===== УСИЛЕНИЯ ПРОИЗВОДСТВА (двойное производство) =====
local BUFF_ITEMS = nil
-- Возвращает усиление предметы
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

-- Собирает план усилений по зданиям.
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

-- Формирует текст о недостающих предметах.
local function missingText(missing)
  local parts = {}
  for _, m in ipairs(missing) do
    table.insert(parts, string.format('%s: нужно %d, есть %d',
      tostring(m.name), m.need, m.have))
  end
  return table.concat(parts, '\n')
end

-- Тик: усиления
local function doBuffsTick(st)
  if not botFlagExists() then buffsDone = false; buffPending = nil; return end
  if not st or st.city_buff ~= true or st.city_buff_production ~= true then buffsDone = false; buffPending = nil; return end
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
          T('status.buffs.partial', tostring(buffPending.sent), buffPending.missing), 'error')
      else
        saveStatus('buffs', true,
          T('status.buffs.done', tostring(buffPending.sent)), 'success')
      end
      log('BUFFS: done sent=' .. tostring(buffPending.sent) .. ' left=0')
      buffsDone = true
      buffPending = nil
    elseif Time.time - buffPending.at > 15 then
      local txt = 'не подтверждено: без усиления ' .. tostring(left) .. ' зданий'
      if buffPending.missing ~= "" then
        txt = txt .. '\nне хватило:\n' .. buffPending.missing
      end
      saveStatus('buffs', false, txt, 'error')
      log('BUFFS: not confirmed left=' .. tostring(left))
      buffsDone = true
      buffPending = nil
    else
      saveStatus('buffs', true,
        T('status.buffs.waiting', tostring(buffPending.sent)), 'running')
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
      saveStatus('buffs', false, T('status.buffs.no_items', missTxt), 'error')
      log('BUFFS: no items: ' .. missTxt)
    else
      saveStatus('buffs', true, T('status.buffs.all'), 'success')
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
    T('status.buffs.sent_list', tostring(sent)), 'running')
  log('BUFFS: sent ' .. tostring(sent) .. ' of ' .. tostring(#plan)
      .. ' missing=' .. missTxt)
end

-- ===== VIP: ежедневный сбор очков + продление статуса =====
local VIP_ITEMS = {
  { id = 21040001, sec = 86400, name = "1 день VIP" },
  { id = 21040005, sec = 3600,  name = "1 час VIP" },
  { id = 21040004, sec = 1800,  name = "30 минут VIP" },
}

-- Форматирует dur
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

-- Тик: VIP
local function doVipTick(st)
  if not botFlagExists() then
    vipDone = false; vipSignAt = nil; vipRenewAt = nil
    vipSignDone = false; vipRenewDone = false; vipSignReqAt = nil
    return
  end
  if not st or st.rewards ~= true or st.vip ~= true then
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
      vipSignText = T("status.vip.signed_before", tostring(days))
      vipSignDone = true
      log('VIP: already signed today')
    elseif not vipSignReqAt then
      local ok = pcall(function()
        local msg = messages_pb.get_vip_sign_reward_req()
        xyd.Backend.get():request(xyd.mid.GET_VIP_SIGN_REWARD, msg)
      end)
      vipSignReqAt = Time.time
      log('VIP: sign request sent ok=' .. tostring(ok))
      saveStatus('vip', true, T('status.vip.signing'), 'running')
      return
    elseif Time.time - vipSignReqAt > 8 then
      vipSignText = T("status.vip.signed")
      vipSignDone = true
      log('VIP: sign sent (not confirmed by data)')
    else
      saveStatus('vip', true, T('status.vip.signing'), 'running')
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
        vipRenewText = T("status.vip.renewed", fmtDur(endT - now))
        vipRenewDone = true
        vipRenewAt = nil
        log('VIP: renew confirmed, end=' .. tostring(endT))
      elseif Time.time - vipRenewAt > 12 then
        vipRenewText = T("status.vip.active_renew_unconfirmed", fmtDur(endT - now))
        vipRenewDone = true
        vipRenewAt = nil
        log('VIP: renew not confirmed')
      else
        saveStatus('vip', true, T('status.vip.renew_wait'), 'running')
        return
      end
    else
      local rest = endT - now
      if rest > 86400 then
        vipRenewText = T("status.vip.active_time", fmtDur(rest))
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
        saveStatus('vip', true, T('status.vip.renewing', fmtDur(sum)), 'running')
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

-- Возвращает остаток ресурсов для инвестиций.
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

-- Выбирает позицию для инвестиций.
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

-- Тик: клан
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
    saveStatus('clan_invest', false,
      'новый клан: пожертвования недоступны первые 4 часа после вступления', 'error')
    log('CLAN: stop, new alliance')
    CLAN.done = true
    return
  end

  if CLAN.limitReached then
    saveStatus('clan_invest', true,
      'лимит инвестиций исчерпан (4 часа) · сделано ' .. tostring(CLAN.sent), 'success')
    log('CLAN: stop, limit reached')
    CLAN.done = true
    return
  end

  if CLAN.at and Time.time - CLAN.at < 1.5 then
    saveStatus('clan_invest', true, T('status.clan.invest_sent', tostring(CLAN.sent)), 'running')
    return
  end
  CLAN.at = nil

  local am, ai = nil, nil
  pcall(function()
    am = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_ALLIANCE)
    ai = am.aiTechInfo_
  end)
  if not am or not ai then
    saveStatus('clan_invest', false, T('status.clan.no_data'), 'error')
    CLAN.done = true
    return
  end

  -- не в клане? клановые функции не выполняем
  local aiID = 0
  pcall(function() aiID = tonumber(am:getAiID()) or 0 end)
  if aiID == 0 then
    saveStatus('clan_invest', false, T('status.clan.not_in'), 'error')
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
      saveStatus('clan_invest', false, T('status.clan.no_recommended'), 'error')
      log('CLAN: no recommendations after 3 requests')
      CLAN.done = true
      CLAN.firstReqAt = nil
      CLAN.reqCount = 0
      CLAN.reqAt = 0
    else
      saveStatus('clan_invest', true, T('status.clan.loading'), 'running')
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
      saveStatus('clan_invest', true, T('status.clan.invest_done', tostring(CLAN.sent)), 'success')
    elseif CLAN.noRes then
      saveStatus('clan_invest', false, T('status.clan.no_res'), 'error')
      log('CLAN: no resources for donate')
    else
      saveStatus('clan_invest', false, T('status.clan.no_recommended'), 'error')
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
    saveStatus('clan_invest', true, T('status.clan.loading'), 'running')
    return
  end

  local rest = -1
  pcall(function() rest = ai:getRestDonateTimes() end)
  if rest == 0 then
    saveStatus('clan_invest', true,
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
      saveStatus('clan_invest', true, T('status.clan.invest_done', tostring(CLAN.sent)), 'success')
      CLAN.done = true
    else
      saveStatus('clan_invest', true, T('status.clan.investing', tostring(kind), tostring(CLAN.sent)), 'running')
    end
  else
    saveStatus('clan_invest', false, T('status.clan.invest_err'), 'error')
    CLAN.done = true
  end
end


-- ===== СОВМЕСТНЫЕ ЗАДАНИЯ (Сокровища альянса) =====
CLAN_ASSIST = { done = false, sent = 0, at = nil, infoAt = nil,
                reqCount = 0, firstReqAt = nil, max = 20, skip = {},
                helpReqAt = nil, helpReqCount = 0,
                helpPendingKey = nil, helpPendingAt = nil, helpTimesBefore = nil,
                nextCheckAt = nil }

-- Отмечает совместное задание выполненным.
function clanAssistDone(action, extra)
  CLAN_ASSIST.sent = CLAN_ASSIST.sent + 1
  CLAN_ASSIST.at = Time.time
  CLAN_ASSIST.nextCheckAt = nil
  log('CLAN_ASSIST: ' .. tostring(action) .. ' ' .. tostring(extra))
  saveStatus('clan_assist', true, 'совместные: ' .. tostring(action) .. ' ('
    .. tostring(CLAN_ASSIST.sent) .. ')', 'running')
end

-- Забирает награду за помощь в совместных.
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

-- Забирает личную награду совместных.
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

-- Помогает другим в совместных заданиях.
function clanAssistHelpOthers(at, others)
  local helpTimes = 0
  pcall(function() helpTimes = at:getHelpTimes() or 0 end)
  if helpTimes <= 0 then return false end
  local activeKey, activeUntil = nil, 0
  pcall(function()
    activeKey = at:getHelpKey()
    activeUntil = tonumber(at:getHelpTime()) or 0
  end)
  if activeKey and activeUntil > xyd.getServerTime() then return false end

  -- Сервер принимает помощь по одному заданию за раз: ждём, пока
  -- задание исчезнет из списка (или уменьшится число попыток), и только
  -- потом отправляем следующее. Иначе остальные запросы теряются.
  local pending = CLAN_ASSIST.helpPendingKey
  if pending then
    local info = (others or {})[pending]
    local before = tonumber(CLAN_ASSIST.helpTimesBefore) or helpTimes
    local confirmed = (not info) or (helpTimes < before)
    if info and not confirmed then
      pcall(function() confirmed = info:isFinished() and true or false end)
    end
    if confirmed then
      CLAN_ASSIST.helpPendingKey = nil
      CLAN_ASSIST.helpPendingAt = nil
      CLAN_ASSIST.helpTimesBefore = nil
    elseif CLAN_ASSIST.helpPendingAt and Time.time - CLAN_ASSIST.helpPendingAt < 5 then
      saveStatus('clan_assist', true, 'совместные задания: помогаю…', 'running')
      return true
    else
      CLAN_ASSIST.helpPendingKey = nil
      CLAN_ASSIST.helpPendingAt = nil
      CLAN_ASSIST.helpTimesBefore = nil
      CLAN_ASSIST.skip[pending] = nil
    end
  end

  for key, info in pairs(others or {}) do
    if info then
      local fin = false
      pcall(function() fin = info:isFinished() end)
      if not fin and not CLAN_ASSIST.skip[key] then
        CLAN_ASSIST.skip[key] = true
        CLAN_ASSIST.helpTimesBefore = helpTimes
        CLAN_ASSIST.helpPendingKey = key
        CLAN_ASSIST.helpPendingAt = Time.time
        local ok = pcall(function()
          local msg = messages_pb.help_open_alliance_treasure_req()
          msg.key = key
          xyd.Backend.get():request(xyd.mid.HELP_OPEN_ALLIANCE_TREASURE, msg)
        end)
        if ok then
          clanAssistDone("помогаю", tostring(key))
          return true
        end
        CLAN_ASSIST.helpPendingKey = nil
        CLAN_ASSIST.helpPendingAt = nil
        CLAN_ASSIST.helpTimesBefore = nil
        CLAN_ASSIST.skip[key] = nil
      end
    end
  end
  return false
end

-- Открывает список совместных заданий.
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

-- Тик: клан совместные задания
function doClanAssistTick(st)
  if not botFlagExists() then
    CLAN_ASSIST.done = false; CLAN_ASSIST.sent = 0; CLAN_ASSIST.at = nil
    CLAN_ASSIST.infoAt = nil; CLAN_ASSIST.reqCount = 0; CLAN_ASSIST.firstReqAt = nil
    CLAN_ASSIST.skip = {}; CLAN_ASSIST.helpReqAt = nil; CLAN_ASSIST.helpReqCount = 0
    CLAN_ASSIST.helpPendingKey = nil; CLAN_ASSIST.helpPendingAt = nil; CLAN_ASSIST.helpTimesBefore = nil
    CLAN_ASSIST.nextCheckAt = nil
    return
  end
  if not st or st.clan ~= true or st.clan_assist ~= true then
    CLAN_ASSIST.done = false; CLAN_ASSIST.sent = 0; CLAN_ASSIST.at = nil
    CLAN_ASSIST.infoAt = nil; CLAN_ASSIST.reqCount = 0; CLAN_ASSIST.firstReqAt = nil
    CLAN_ASSIST.skip = {}; CLAN_ASSIST.helpReqAt = nil; CLAN_ASSIST.helpReqCount = 0
    CLAN_ASSIST.helpPendingKey = nil; CLAN_ASSIST.helpPendingAt = nil; CLAN_ASSIST.helpTimesBefore = nil
    CLAN_ASSIST.nextCheckAt = nil
    return
  end
  if CLAN_ASSIST.done then return end
  if CLAN_ASSIST.nextCheckAt and Time.time < CLAN_ASSIST.nextCheckAt then return end
  if not gameReady() then return end

  local am, aiID = nil, 0
  pcall(function()
    am = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_ALLIANCE)
    aiID = tonumber(am:getAiID()) or 0
  end)
  if not am or aiID == 0 then
    saveStatus('clan_assist', false, T('status.clan.not_in'), 'error')
    CLAN_ASSIST.done = true
    return
  end

  local at = nil
  pcall(function()
    at = xyd.ModelManager.get():loadModel(xyd.ModelType.ALLIANCE_TREASURE)
  end)
  if not at then
    saveStatus('clan_assist', false, T('status.clan.no_treasure'), 'error')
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

  -- Список помощи приходит отдельным запросом. Его нельзя пропускать,
  -- если уже есть другие списки/задания, иначе бот не увидит чужие задания.
  local helpTimes = 0
  pcall(function() helpTimes = at:getHelpTimes() or 0 end)
  local activeHelpKey, activeHelpUntil = nil, 0
  pcall(function()
    activeHelpKey = at:getHelpKey()
    activeHelpUntil = tonumber(at:getHelpTime()) or 0
  end)
  local helpActive = activeHelpKey and activeHelpUntil > xyd.getServerTime()
  if not helpActive and (not others or next(others) == nil) and helpTimes > 0 then
    if (CLAN_ASSIST.helpReqCount or 0) == 0 then
      CLAN_ASSIST.helpReqCount = 1
      CLAN_ASSIST.helpReqAt = Time.time
      pcall(function()
        local hm = messages_pb.get_help_treasures_info_req()
        xyd.Backend.get():request(xyd.mid.GET_HELP_TREASURES_INFO, hm)
      end)
      log('CLAN_ASSIST: request help list')
      saveStatus('clan_assist', true, T('status.clan.joint_loading'), 'running')
      return
    end
    if CLAN_ASSIST.helpReqAt and Time.time - CLAN_ASSIST.helpReqAt < 3 then
      saveStatus('clan_assist', true, T('status.clan.joint_loading'), 'running')
      return
    end
  end

  if not helpActive and #myList == 0 and next(others) == nil and #list == 0 then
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
      saveStatus('clan_assist', true, T('status.clan.joint_none'), 'success')
      CLAN_ASSIST.done = true
    else
      saveStatus('clan_assist', true, T('status.clan.joint_loading'), 'running')
    end
    return
  end

  if CLAN_ASSIST.sent >= CLAN_ASSIST.max then
    saveStatus('clan_assist', true, 'совместные задания: выполнено действий '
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
  if helpActive then
    saveStatus('clan_assist', true, 'совместные задания: помощь уже идёт', 'success')
  else
    saveStatus('clan_assist', true, string.format(
      'совместные задания: нечего выполнять (мои %d, помощь %d, награды %d, список %d)',
      cntMy, cntOthers, cntRew, cntList), 'success')
  end
  log('CLAN_ASSIST: nothing to do my=' .. cntMy .. ' others=' .. cntOthers
      .. ' rewards=' .. cntRew .. ' list=' .. cntList)
  -- Не помечаем функцию выполненной навсегда: награда/список помощи/
  -- бесплатное открытие могут появиться через несколько секунд или позже
  -- по таймеру. Пока бот активен, перепроверяем каждые 5 секунд.
  CLAN_ASSIST.nextCheckAt = Time.time + 5
end

-- Выводит в лог сокровища.
function dumpTreasure()
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/treasure_dump.json", "w")
  if not f then return end
  local out = {}
  pcall(function()
    local at = xyd.ModelManager.get():loadModel(xyd.ModelType.ALLIANCE_TREASURE)
    local now = xyd.getServerTime()
    -- Преобразует таблицу в список.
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

-- Тик: клан помощь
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
    saveStatus('clan_help', false, T('status.clan.not_in'), 'error')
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
      saveStatus('clan_help', true, T('status.clan.help_none'), 'success')
      CLAN_HELP.done = true
    else
      saveStatus('clan_help', true, T('status.clan.help_loading'), 'running')
    end
    return
  end

  if CLAN_HELP.sent >= CLAN_HELP.max then
    saveStatus('clan_help', true, T('status.clan.help_done', tostring(CLAN_HELP.sent)), 'success')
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
  saveStatus('clan_help', true, T('status.clan.help_doing', tostring(CLAN_HELP.sent)), 'running')
end

-- ===== ПОДАРКИ КЛАНА (склад альянса) =====
CLAN_GIFTS = { done = false, got = 0, at = nil, reqAt = nil, reqDone = false, tries = 0 }

-- Тик: клан подарки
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
    saveStatus('clan_gifts', false, T('status.clan.not_in'), 'error')
    CLAN_GIFTS.done = true
    return
  end

  local gf = nil
  pcall(function() gf = xyd.ModelManager.get():loadModel(xyd.ModelType.ALLIANCE_GIFT) end)
  if not gf then
    saveStatus('clan_gifts', false, 'нет данных склада альянса', 'error')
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
        saveStatus('clan_gifts', true, T('status.clan.gifts_none'), 'success')
        log('CLAN_GIFTS: done, no items (tries=' .. tostring(CLAN_GIFTS.tries) .. ')')
        CLAN_GIFTS.done = true
        return
      end
      saveStatus('clan_gifts', true, T('status.clan.gifts_loading'), 'running')
      if not CLAN_GIFTS.dbgAt or Time.time - CLAN_GIFTS.dbgAt > 10 then
        CLAN_GIFTS.dbgAt = Time.time
        log('CLAN_GIFTS: tick cnt=0 tries=' .. tostring(CLAN_GIFTS.tries or 0)
            .. ' reqAt=' .. tostring(CLAN_GIFTS.reqAt)
            .. ' now=' .. tostring(math.floor(Time.time)))
      end
      return
    end
    if CLAN_GIFTS.got > 0 then
      saveStatus('clan_gifts', true, 'подарки клана: забрано ' .. tostring(CLAN_GIFTS.got), 'success')
    else
      saveStatus('clan_gifts', true, T('status.clan.gifts_none'), 'success')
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
    saveStatus('clan_gifts', true, 'подарки клана: забираю (' .. tostring(CLAN_GIFTS.got) .. ')', 'running')
  else
    saveStatus('clan_gifts', false, 'подарки клана: ошибка запроса', 'error')
    CLAN_GIFTS.done = true
  end
end

-- Оборачивает диспетчер событий (перехват).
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
              if ct == true then
                saveStatus('login', true, 'вход выполнен', 'success')
              end
            end)
          end

            if not QUIET_START then
              log('EV ' .. n .. ' ' .. dumpMsg(event and event.params))
            end
            if n:find('ALLIANCE_GARDEN') then
              pcall(function()
              end)
            end
            if n:find('MEMBER_GARDEN') then
              pcall(function()
              end)
            end
            if n:find('ERROR') or n == '61440' then
              pcall(function()
                local p = event and event.params
                local ec = nil
                if p then
                  ec = p.error_code or p.code or (p.error and p.error.code)
                end
                log('ERR ' .. tostring(n) .. ' code=' .. tostring(ec))
              if p and tonumber(p.err_mid) == 39 then
                log('BUY_ITEM ERR code=' .. tostring(ec))
                if tonumber(ec) == 2011 then
                  CITYBUFF = CITYBUFF or {}
                  CITYBUFF.noGold = true
                  log('CITYBUFF: недостаточно золота (buy_item)')
                end
              end
                pcall(function()
                  if (ec == 5001 or ec == 1101) and GARDEN_SELL_PENDING then
                    GARDEN_SELL_DENIED[GARDEN_SELL_PENDING] = true
                    log('SELL SKIP: ' .. tostring(GARDEN_SELL_PENDING) .. ' ec=' .. tostring(ec))
                    GARDEN_SELL_PENDING = nil

                  end
                  if (ec == 1110 or ec == 1101) and GARDEN_BUY_PENDING then
                    if GARDEN_BUY_NUM > 1 then
                      GARDEN_BUY_NUM = math.max(1, math.floor(GARDEN_BUY_NUM / 2))
                      log('BUY PACK DOWN: ' .. tostring(GARDEN_BUY_NUM))
                    else
                      GARDEN_DONE[GARDEN_BUY_PENDING] = true
                      log('BUY STOP: id=' .. tostring(GARDEN_BUY_PENDING) .. ' ec=' .. tostring(ec))
                    end
                    GARDEN_BUY_PENDING = nil
                  end
                end)
                pcall(function()
                  log('ERR full: ' .. tostring(dumpProto(msg)))
                  log('ERR obj type=' .. type(msg))
                  local kv = {}
                  for k, v in pairs(msg) do
                    if k ~= "_listener" and k ~= "_parent_message" and k ~= "_message_descriptor" then
                      table.insert(kv, tostring(k) .. "=" .. tostring(v))
                    end
                  end
                  log('ERR keys: ' .. table.concat(kv, " , "))
                  local okd, d = pcall(function()
                    return msg._message_descriptor and msg._message_descriptor.name
                  end)
                  log('ERR desc: ' .. tostring(okd) .. ' ' .. tostring(d))
                end)
                pcall(function()
                  TRAIN_LAST.errCode = tonumber(ec) or 0
                  TRAIN_LAST.errAt = Time.time
                end)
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
               or n:find('USE_RESOURCE') or n:find('DOUBLE')
               or n:find('PLANT') or n:find('SEED') or n:find('HARVEST') then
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
            if n:find('TRAIN_ARMY') or n:find('COLLECT_TRAIN') then
              local okT, dumpT = pcall(function() return dumpProto(msg) end)
              if okT then log('TRAIN full: ' .. tostring(dumpT)) end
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
          pcall(function() log("TIP PARAMS: " .. tostring(dumpProto(params))) end)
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
  -- [MOD] точная копия игры: sortByWeight (+WeightBestID первым) + sortByLoad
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
  for i = #list, 1, -1 do
    if tonumber(list[i].armyID) == 12040002 then
      local sp = table.remove(list, i)
      table.insert(list, 1, sp)
      break
    end
  end
  local restLoadNum = needLoad or 0
  local limitNum = nil
  pcall(function() limitNum = tonumber(xyd.getMarchSoldierNumLimit()) end)
  local restSoldierNum = limitNum
  local loadBuff = 0
  pcall(function() loadBuff = xyd.tables.buff:calcBuffValueByType(xyd.BuffEffectType.Soldier_Load) end)
  local singleBuffCache = {}
  local win = nil
  pcall(function() win = xyd.WindowManager.get():getWindow("march_window") end)
  if win then
    pcall(function() if win.getLimitNum then limitNum = win:getLimitNum() end end)
    pcall(function() if win.targetTotalNum_ then limitNum = math.min(limitNum, win.targetTotalNum_) end end)
    pcall(function() if win.totalLoadNum_ then restLoadNum = win.totalLoadNum_ end end)
  end
  local out = {}
  for _, d in ipairs(list) do
    local load = 1
    pcall(function() load = tonumber(xyd.getArmyRealLoadWithCache(d.armyID, loadBuff, singleBuffCache)) or 1 end)
    if not load or load <= 0 then load = 1 end
    local totalNum = d.totalNum
    local totalLoad = load * totalNum
    local take = 0
    if restSoldierNum and restLoadNum >= totalLoad and totalNum <= restSoldierNum then
      take = totalNum
      restLoadNum = restLoadNum - totalLoad
      restSoldierNum = restSoldierNum - totalNum
    else
      take = math.min(math.ceil(restLoadNum / load), restSoldierNum or math.ceil(restLoadNum / load))
      restLoadNum = 0
      restSoldierNum = 0
    end
    if take > 0 then
      table.insert(out, { id = d.armyID, num = take })
    end
  end
  return out
end

-- Обработчик события одиночный точку
local function onSinglePoint(event)
  pcall(function()
    local pr = event and event.params
    local pt = pr and pr.points and pr.points[1] or pr
    if pt then logResPoints({ pt }, "point") end
  end)
  -- сбор: подбор состава как в игре (без окна)
  if gatherAwaitPoint then
    pcall(function()
      if miningBlocked then
        gatherAwaitPoint = nil
        log('GATHER: late point ignored (mining blocked)')
        return
      end
      local pr = event and event.params
      local pt = pr and pr.points and pr.points[1] or pr
      if not pt then return end
      local num = tonumber(pt.resource_num) or 0
      local rid = pt.resource_id
      local weight = 1
      pcall(function() local gt = tonumber(xyd.tables.gather:getType(rid)); local wm = {[0]=1,[1]=24,[2]=6,[3]=1}; weight = wm[gt] or tonumber(xyd.tables.misc:getResourceWeight(gt)) or 1 end)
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
      gkey = tostring(x) .. ',' .. tostring(y)
      do
        local now = Time.time
        for k, t in pairs(gatherSentPts) do
          if now - t > 3600 then gatherSentPts[k] = nil end
        end
        if gatherSentPts[gkey] and (now - gatherSentPts[gkey]) < GATHER_DUP_TTL then
          log('GATHER: duplicate point ' .. gkey .. ' sent ' .. tostring(math.floor(now - gatherSentPts[gkey])) .. 's ago -> skip')
          return
        end
      end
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
      gatherSentPts[gkey] = Time.time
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

-- Регистрирует обработчики событий игры.
local function registerEvents()
  wrapDispatcher()
  pcall(function()
    xyd.EventDispatcher.inner():addEventListener(xyd.event.GET_SURFACE_INFO_AROUND_POINT, onSurfaceInfo)
    xyd.EventDispatcher.inner():addEventListener(xyd.event.GET_SINGLE_POINT_INFO, onSinglePoint)
    xyd.EventDispatcher.inner():addEventListener(xyd.event.FIND_MONSTER_OR_RESOURCE, onFindMonster)
  xyd.EventDispatcher.inner():addEventListener(xyd.event.GET_BUILDINGS_RESOURCE, function(e)
    saveStatus('resources', true, RES_TEXT or 'собрано', 'success')
    log('STATUS: resources collected')
  end)
    pcall(function()
      xyd.EventDispatcher.inner():addEventListener(xyd.event.GET_GARDEN_INFO, onGardenInfo)
      xyd.EventDispatcher.inner():addEventListener(xyd.event.GET_FREE_SEED, onFreeSeed)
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
-- Сохраняет account информацию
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


-- Создаёт UI-элемент (панель мода).
local function build()
  statusTable = {}
  statusUid = nil
  registerEvents()
  pcall(function() uilog("READY", "mod", nil, "логирование уведомлений активно") end)
  log('mod: silent mode, no UI')
  return true
end

-- Обновляет состояние атаки/марша.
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

-- Временное завершение криминала (нет войск/линий): разрешаем
-- перезапуск, когда появится свободная линия/войска. Лимиты атак,
-- энергии и времени сюда не попадают — они завершают криминал штатно.
function markCriminalTemporaryDone()
  criminalDone = true
  CRIMINAL_REARM.pending = true
  local fl = 0
  pcall(function()
    fl = tonumber(freeMarchLines()) or 0
  end)
  CRIMINAL_REARM.free = fl
end

-- формат времени: 125 -> "2:05"
local function fmtTime(sec)
  sec = math.max(0, math.floor(tonumber(sec) or 0))
  return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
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

GATHER_LEVEL = GATHER_LEVEL or nil   -- текущий уровень поиска (понижается при неудаче)

-- Выполняет сбор ресурсов ресурс
function doGatherRes(rtype, level)   -- глобальная: поиск ресурсной точки (не путать с doGather-scan)
  if not gameReady() then return end
  GATHER_LEVEL = level
  if not vipActive() then
    saveStatus('mining', false, T('status.mining.vip'), 'error')
    miningBlocked = true
    return
  end
  -- авто-понижение уровня: ищем точку с level вниз до 1
  local id, usedLevel = nil, nil
  for lv = level, 1, -1 do
    local cur = nil
    pcall(function()
      cur = xyd.tables.gather:getIDByTypeAndLevel(rtype, lv)
    end)
    if cur then
      id = cur
      usedLevel = lv
      break
    end
  end
  if not id then
    local rng = (level > 1) and ('1-' .. tostring(level)) or tostring(level)
    saveStatus('mining', false, T('status.mining.no_point', resName(rtype), rng), 'error')
    log('GATHER: no point type=' .. tostring(rtype) .. ' levels 1-' .. tostring(level))
    return
  end
  if usedLevel ~= level then
    log('GATHER: level lowered ' .. tostring(level) .. ' -> ' .. tostring(usedLevel))
  end
  GATHER_LAST = { rtype = rtype, startLevel = level, level = usedLevel, id = id }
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
    saveStatus('mining', true, T('status.mining.searching', resName(rtype), tostring(level)), 'running')
  end
  log('GATHER: find type=' .. tostring(rtype) .. ' lv=' .. tostring(level) .. ' id=' .. tostring(id))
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

-- Пытается use энергию предмет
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

-- Проверяет, активен ли VIP.
function vipActive()   -- глобальная: активен ли VIP
  local now = 0
  pcall(function() now = tonumber(xyd.getServerTime()) or 0 end)
  local endT = 0
  pcall(function() endT = tonumber(playerModel():getVipEndTime()) or 0 end)
  if endT == 0 then
    -- данные VIP ещё не загрузились — не блокируем поиск
    return true
  end
  return endT > now
end

-- Владыка улиц (Street King / RadarTask), отдельный режим криминала.
STREETKING_STATE = STREETKING_STATE or { sent = 0, pending = {} }
function STREETKING_RESET()
  local s = STREETKING_STATE
  s.sent = 0
  s.startedAt = nil
  s.claimAt = nil
  s.infoAt = nil
  s.pending = {}
  formationWaitAt = nil
end

function doStreetKingTick(st)
  if not gameReady() then return end
  local rm = xyd.ModelManager.get():loadModel(xyd.ModelType.RADAR_TASK)
  if not rm then
    saveStatus('criminal', false, 'Владыка улиц: модель заданий недоступна', 'error')
    return
  end
  local state = STREETKING_STATE
  state.pending = state.pending or {}
  local now = xyd.getServerTime()
  local nowT = Time.time
  local level, exp = 0, 0
  pcall(function()
    level = tonumber(rm:getAuthorityLevel()) or 0
    exp = tonumber(rm:getExp()) or 0
  end)
  local function pref()
    return string.format('Владыка ур.%s (%s опыта)', tostring(level), tostring(exp))
  end

  local tasks = {}
  pcall(function() tasks = rm:getAllTasks() or {} end)
  if #tasks == 0 then
    local requested = false
    if (not state.infoAt) or (nowT - state.infoAt) > 20 then
      state.infoAt = nowT
      local ok = pcall(function() rm:checkRequest() end)
      if not ok then
        saveStatus('criminal', false, pref() .. ' · ошибка запроса заданий', 'error')
        return
      end
      requested = true
    end
    saveStatus('criminal', true, pref() .. (requested and ' · загружаю задания' or ' · ожидаю задания'), 'running')
    return
  end

  -- Сначала забираем награды за все завершённые задания.
  local finished = {}
  for _, ti in ipairs(tasks) do
    local fin = false
    pcall(function() fin = ti:isFinished() end)
    if fin then finished[#finished + 1] = ti end
  end
  if #finished > 0 then
    if state.claimAt and (nowT - state.claimAt) < 20 then
      saveStatus('criminal', true,
        string.format('%s · забираю награды (%d)', pref(), #finished), 'running')
      return
    end
    local msg = messages_pb.street_king_get_task_reward_req()
    for _, ti in ipairs(finished) do
      local uid = 0
      pcall(function() uid = tonumber(ti:getID()) or 0 end)
      if uid ~= 0 then table.insert(msg.unique_ids, uid) end
    end
    if #msg.unique_ids == 0 then
      saveStatus('criminal', false, pref() .. ' · не удалось определить готовые задания', 'error')
      return
    end
    local ok, err = pcall(function()
      xyd.Backend.get():request(xyd.mid.STREET_KING_GET_TASK_REWARD, msg)
    end)
    if not ok then
      saveStatus('criminal', false, pref() .. ' · ошибка получения наград: ' .. tostring(err), 'error')
      return
    end
    state.claimAt = nowT
    log('STREETKING: claim ' .. tostring(#msg.unique_ids))
    saveStatus('criminal', true,
      string.format('%s · забираю награды (%d)', pref(), #msg.unique_ids), 'running')
    return
  end
  state.claimAt = nil

  local refresh = 0
  pcall(function() refresh = tonumber(rm:getNextRefreshTime()) or 0 end)
  if refresh > 0 and now >= refresh + 2 then
    if (not state.infoAt) or (nowT - state.infoAt) > 10 then
      state.infoAt = nowT
      pcall(function() rm:checkRequest() end)
    end
    saveStatus('criminal', true, pref() .. ' · обновляю задания', 'running')
    return
  end

  local attackLimit = tonumber(st.criminal_attack_limit) or 0
  if attackLimit > 0 and (state.sent or 0) >= attackLimit then
    saveStatus('criminal', true, pref() .. string.format(' · лимит атак: %d', attackLimit), 'success')
    return
  end
  if state.startedAt and (nowT - state.startedAt) > 360 then
    saveStatus('criminal', true,
      pref() .. string.format(' · лимит времени; атак: %d', state.sent or 0), 'success')
    return
  end

  local mission = xyd.tables.radarTaskMission
  local supported = { [0] = true, [1] = true, [2] = true, [3] = true, [5] = true }
  local inProgress, unsupported = 0, 0
  local cand1, candOther = nil, nil
  for _, ti in ipairs(tasks) do
    local fin = false
    pcall(function() fin = ti:isFinished() end)
    if not fin then
      local tid, typ, mid = 0, 0, 0
      pcall(function()
        tid = tonumber(ti:getTaskID()) or 0
        typ = tonumber(mission:getType(tid)) or 0
        mid = tonumber(ti:getMonsterID()) or 0
      end)
      local x, y = 0, 0
      pcall(function()
        local p = ti:getPosition()
        x = tonumber(p.x) or 0
        y = tonumber(p.y) or 0
      end)
      if supported[typ] and mid > 0 then
        local marching = false
        pcall(function() marching = ti:isMarchingToTask() end)
        local uid = 0
        pcall(function() uid = tonumber(ti:getID()) or 0 end)
        local pendingAt = state.pending[uid]
        local pending = pendingAt and (nowT - pendingAt) < 60
        if marching or pending then
          inProgress = inProgress + 1
        else
          local rec = { ti = ti, uid = uid, tid = tid, typ = typ, mid = mid, x = x, y = y }
          if typ == 1 and not cand1 then
            cand1 = rec
          elseif not candOther then
            candOther = rec
          end
        end
      else
        unsupported = unsupported + 1
      end
    end
  end
  local cand = cand1 or candOther
  if not cand then
    if inProgress > 0 then
      saveStatus('criminal', true,
        pref() .. string.format(' · боевые задания уже в пути (%d)', inProgress), 'success')
    elseif unsupported > 0 then
      saveStatus('criminal', false,
        pref() .. string.format(' · нет поддерживаемых боевых заданий (других типов: %d)', unsupported), 'error')
    else
      saveStatus('criminal', true, pref() .. ' · заданий нет', 'success')
    end
    return
  end

  local typeLabel = ''
  local typeKey = 'missioncontent_type' .. tostring(cand.typ)
  local okLbl, lbl = pcall(function() return __(typeKey) end)
  if okLbl and lbl and tostring(lbl) ~= typeKey then typeLabel = tostring(lbl) end
  if typeLabel == '' then typeLabel = 'Задание улицы' end
  local taskLvl = 0
  pcall(function() taskLvl = tonumber(mission:getLevel(cand.tid)) or 0 end)
  local taskDesc = typeLabel
  if taskLvl > 0 then taskDesc = taskDesc .. ' ур.' .. tostring(taskLvl) end

  local free, used, limit = freeMarchLines()
  free = tonumber(free) or 0
  used = tonumber(used) or 0
  limit = tonumber(limit) or 0
  if free <= 0 then
    local rem = tonumber(criminalRemain()) or 0
    if rem > 0 and rem <= 180 then
      saveStatus('criminal', true,
        pref() .. ' · линии заняты (' .. tostring(used) .. '/' .. tostring(limit) .. ') · ждём ' .. fmtTime(rem),
        'running')
    else
      saveStatus('criminal', true,
        pref() .. ' · все линии заняты (' .. tostring(used) .. '/' .. tostring(limit) .. ') · пропуск',
        'success')
    end
    return
  end

  local tili, need = 0, 0
  pcall(function() tili = tonumber(playerModel():getTili()) or 0 end)
  pcall(function() need = tonumber(xyd.tables.monster:getUsedPower(cand.mid)) or 0 end)
  if need > 0 and tili < need then
    if st.criminal_use_energy_items and tryUseEnergyItem() then
      saveStatus('criminal', true,
        pref() .. ' · энергии нет (' .. tostring(tili) .. '/' .. tostring(need) .. ') — пополняю предметом',
        'running')
    else
      saveStatus('criminal', false,
        pref() .. ' · нет энергии (' .. tostring(tili) .. '/' .. tostring(need) .. ')', 'error')
    end
    return
  end

  local form = tonumber(st.criminal_formation) or 0
  if form > 0 and FORMATION_EMPTY[form] then form = 0 end
  if form > 0 then
    local _, total = 0, 0
    pcall(function() _, total = buildFormationArmy(form) end)
    if not total or total <= 0 then
      if not formationWaitAt then formationWaitAt = Time.time end
      if Time.time - formationWaitAt < 10 then
        saveStatus('criminal', true, pref() .. ' · ждём формирования ' .. tostring(form), 'running')
        return
      end
      FORMATION_EMPTY[form] = true
      form = 0
    else
      formationWaitAt = nil
    end
  end
  if form <= 0 then
    local army = buildDefaultArmy()
    if not army or #army == 0 then
      saveStatus('criminal', false, pref() .. ' · нет свободных войск', 'error')
      return
    end
  end

  state.pending[cand.uid] = nowT
  local sent
  if form > 0 then
    sent = sendFormationAttack(cand.x, cand.y, cand.mid, form, cand.uid)
  else
    sent = sendDefaultAttack(cand.x, cand.y, cand.mid, cand.uid)
  end
  if not sent then
    state.pending[cand.uid] = nil
    saveStatus('criminal', false, pref() .. ' · не удалось отправить атаку на «' .. taskDesc .. '»', 'error')
    return
  end
  state.sent = (state.sent or 0) + 1
  if not state.startedAt then state.startedAt = nowT end
  log('STREETKING: attack uid=' .. tostring(cand.uid) .. ' task=' .. tostring(cand.tid)
      .. ' type=' .. tostring(cand.typ) .. ' monster=' .. tostring(cand.mid)
      .. ' x=' .. tostring(cand.x) .. ' y=' .. tostring(cand.y))
  saveStatus('criminal', true,
    pref() .. ' · «' .. taskDesc .. '» · атака запущена', 'running')
end

-- Тик: криминал
local function doCriminalTick(st)
  -- все функции работают только при включённом боте (файл bot_on)
  if not botFlagExists() then
    CRIMINAL_REARM.pending = false
    CRIMINAL_REARM.free = nil
    criminalDone = false
    criminalStartedAt = nil
    return
  end
  if not st or st.criminal ~= true then
    CRIMINAL_REARM.pending = false
    CRIMINAL_REARM.free = nil
    criminalDone = false    -- ????? ??? ?????????? ???????
    criminalStartedAt = nil
    return
  end
  if (st.criminal_mode or "street") == "king" then
    return doStreetKingTick(st)
  end
  if criminalDone then
    criminalStartedAt = nil
    if CRIMINAL_REARM.pending and st and st.criminal == true then
      local freeNow = 0
      pcall(function()
        freeNow = tonumber(freeMarchLines()) or 0
      end)
      if CRIMINAL_REARM.free == nil then CRIMINAL_REARM.free = freeNow end
      if freeNow > CRIMINAL_REARM.free then
        local oldFree = CRIMINAL_REARM.free
        criminalDone = false
        CRIMINAL_REARM.pending = false
        CRIMINAL_REARM.free = nil
        criminalCycle = false
        criminalWaiting = false
        criminalSentCount = 0
        log('CRIMINAL: rearm after free line ' .. tostring(oldFree) .. ' -> ' .. tostring(freeNow))
      else
        if freeNow < CRIMINAL_REARM.free then CRIMINAL_REARM.free = freeNow end
        return
      end
    else
      return
    end
  end
  if not gameReady() then return end
  -- лимит времени за заход: не упираться в 10-минутный таймаут бота.
  -- Пока есть энергия (>30), не обрываем криминал по времени, иначе энергия простаивает.
  local tili = 0
  pcall(function() tili = tonumber(playerModel():getTili()) or 0 end)
  if criminalCycle and criminalStartedAt and (Time.time - criminalStartedAt) > 360 and tili <= 30 then
    saveStatus('criminal', true,
      string.format('выполнено: отправлено %d (лимит времени)', criminalSentCount), 'success')
    log('CRIMINAL: done by time sent=' .. tostring(criminalSentCount))
    criminalSentCount = 0
    criminalDone = true
    criminalCycle = false
    criminalStartedAt = nil
    return
  end
  if not vipActive() then
    saveStatus('criminal', false, T('status.criminal.vip'), 'error')
    criminalCycle = false
    return
  end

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
      saveStatus('criminal', true,
        'линии заняты ' .. linesTxt .. ' · атаки вернутся через ' .. fmtTime(atkMax)
        .. ' (> 3 мин) · пропуск', 'success')
      log('CRIMINAL: stop, attack return ' .. tostring(math.floor(atkMax)) .. 's (>3m)')
    else
      saveStatus('criminal', true,
        'все линии на ресурсах ' .. linesTxt .. ' · ждать долго · пропуск', 'success')
      log('CRIMINAL: stop, all lines busy with resource marches')
    end
    criminalSentCount = 0
    criminalCycle = false
    markCriminalTemporaryDone()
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
    saveStatus('criminal', true,
      'возврат ' .. fmtTime(remain) .. ' (> 3 мин)', 'success')
    log('CRIMINAL: stop, march return ' .. tostring(math.floor(remain)) .. 's')
    criminalSentCount = 0
    markCriminalTemporaryDone()
    criminalCycle = false
    return
  end

  if attackScanState == 'scanning' and Time.time - attackScanAt < 15 then
    return
  end
  -- формирование: если состав пуст, ждём до 10 c, затем шлём как игра
  if form > 0 and FORMATION_EMPTY[form] then
    form = 0
    criminalFormation = 0
  end
  if form > 0 then
    local _, ftotal = buildFormationArmy(form)
    if not ftotal or ftotal <= 0 then
      if not formationWaitAt then formationWaitAt = Time.time end
      if Time.time - formationWaitAt < 10 then
        saveStatus('criminal', true,
          T('status.criminal.formation_wait', tostring(form)), 'running')
        return
      end
      log('CRIMINAL: formation ' .. tostring(form) .. ' empty after 10s -> default army')
      FORMATION_EMPTY[form] = true
      criminalFormation = 0
      formationWaitAt = nil
    else
      criminalFormation = form
      formationWaitAt = nil
    end
  else
    local army0 = buildDefaultArmy()
    if not army0 or #army0 == 0 then
      saveStatus('criminal', false, T('status.criminal.no_troops'), 'error')
      log('CRIMINAL: no free troops')
      criminalSentCount = 0
      criminalCycle = false
      markCriminalTemporaryDone()
      return
    end
    criminalFormation = 0
    formationWaitAt = nil
  end

  ATK_MONSTER_LEVEL = level
  attackTargetID = mid
  if not criminalCycle then
    criminalSentCount = 0
    criminalStartedAt = Time.time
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

BARRACK_NAMES = {   -- глобальная (LuaJIT: лимит 200 локальных)
  [16] = "Лагерь головорезов",
  [17] = "Лагерь байкеров",
  [18] = "Центр авто",
  [19] = "Лагерь стрелков",
}
-- Возвращает название казармы по id.
function barrackName(bid)   -- глобальная
  return BARRACK_NAMES[tonumber(bid) or 0] or ("Казарма " .. tostring(bid))
end

-- Возвращает тренировку state
function getTrainState(bid)   -- глобальная
  local bidn = tonumber(bid) or 0
  local res = nil
  pcall(function()
    local bm = xyd.ModelManager.get():loadModel(xyd.ModelType.BUILDING)
    local all = bm:getAllInfosByCategory()
    for _, list in pairs(all or {}) do
      for _, info in ipairs(list or {}) do
        local id = 0
        pcall(function() id = tonumber(info:getID()) end)
        if id == bidn then
          res = {}
          pcall(function() res.num = tonumber(info:getTrainNum()) or 0 end)
          pcall(function() res.endTime = tonumber(info:getEndTime()) or 0 end)
          pcall(function() res.armyID = tonumber(info:getTrainID()) or 0 end)
          pcall(function() res.startTime = tonumber(info:getStartTime()) or 0 end)
          return
        end
      end
    end
  end)
  return res
end


-- Открывает тренировку окно
function openTrainWindow(bid)   -- глобальная
  local b = tonumber(bid) or 19
  local tries = {
    { building_id = b }, { id = b }, { buildingID = b }, { bid = b },
  }
  for i, params in ipairs(tries) do
    local ok = pcall(function()
      xyd.WindowManager.get():openWindow("new_soldier_window", params)
    end)
    log('TRAINWIN: try' .. tostring(i) .. ' ok=' .. tostring(ok))
    if ok then return true end
  end
  return false
end

-- Выводит в лог состояние окна тренировки.
function dumpTrainWindow()   -- глобальная
  local out = {}
  pcall(function()
    local w = xyd.WindowManager.get():getWindow("new_soldier_window")
    if not w then out.error = "no window" return end
    local methods = { "getMaxNum", "getMax", "getSliderMax", "getMaxCount",
                      "getMaxSoldierNum", "getArmyNum", "getBuildingID",
                      "getMaxTrainNum", "getMaxNumByLevel", "getMaxValue",
                      "getMaxArmyNum", "getCurNum", "getSelectedNum" }
    for _, m in ipairs(methods) do
      local ok, v = pcall(function() return w[m](w) end)
      if ok and v ~= nil then out[m] = tostring(v) end
    end
  end)
  local kv = {}
  for k, v in pairs(out) do
    table.insert(kv, string.format('"%s":"%s"', tostring(k), tostring(v)))
  end
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/train_window.json", "w")
  if f then
    f:write("{" .. table.concat(kv, ",") .. "}")
    f:close()
  end
  log('dumpTrainWindow: ' .. tostring(#kv))
end

-- Выводит в лог лимит армии.
function dumpArmyLimit()   -- глобальная
  local out = {}
  pcall(function()
    local pm = playerModel()
    local methods = { "getArmyNum", "getArmyLimit", "getMaxArmyCount",
                      "getArmyMaxNum", "getMaxArmyNum", "getArmyCapacity",
                      "getArmyCap", "getMaxArmy", "getMaxArmyLimit",
                      "getArmyNumLimit", "getSoldierLimit", "getMaxSoldierNum",
                      "getMaxSoldierCount", "getArmyCount", "getMaxArmyAmount" }
    for _, m in ipairs(methods) do
      local ok, v = pcall(function() return pm[m](pm) end)
      if ok and v ~= nil then out["pm:" .. m] = tostring(v) end
    end
  end)
  pcall(function()
    local g = xyd.Global
    if g then
      for _, k in ipairs({ "armyLimit", "armyCap", "armyCapacity", "armyMax",
                           "maxArmy", "soldierLimit", "maxSoldier", "armyNum",
                           "armyCount", "army_limit", "army_cap", "army_num" }) do
        local ok, v = pcall(function() return g[k] end)
        if ok and v ~= nil then out["Global." .. k] = tostring(v) end
      end
    end
  end)
  pcall(function()
    local mm = xyd.ModelManager.get()
    for _, mt in ipairs({ "SELF_PLAYER", "ARMY", "BUILDING", "KINGDOM" }) do
      local md = nil
      pcall(function() md = mm:loadModel(xyd.ModelType[mt]) end)
      if md then
        for _, m in ipairs({ "getArmyLimit", "getArmyMax", "getMaxArmyNum",
                             "getArmyCapacity", "getMaxArmyCount", "getArmyNum" }) do
          local ok, v = pcall(function() return md[m](md) end)
          if ok and v ~= nil then out[mt .. ":" .. m] = tostring(v) end
        end
      end
    end
  end)
  local kv = {}
  for k, v in pairs(out) do
    table.insert(kv, string.format('"%s":"%s"', tostring(k), tostring(v)))
  end
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/army_limit.json", "w")
  if f then
    f:write("{" .. table.concat(kv, ",") .. "}")
    f:close()
  end
  log('dumpArmyLimit: ' .. tostring(#kv))
end

-- Выводит в лог модель армии.
function dumpArmyModel()   -- глобальная
  local out = {}
  pcall(function()
    local am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY)
    local methods = { "getMaxArmyNum", "getArmyMaxNum", "getMaxNum", "getLimit",
                      "getArmyLimit", "getCapacity", "getTotalNum", "getArmyNum",
                      "getMaxNumByArmyID", "getMaxNumByArmyId", "getMaxArmyCount",
                      "getMaxTrainNum", "getArmyCapacity", "getMaxCapacity" }
    for _, m in ipairs(methods) do
      local ok, v = pcall(function() return am[m](am) end)
      if ok and v ~= nil then out["army:" .. m] = tostring(v) end
    end
    for _, m in ipairs({ "getMaxNum", "getMaxArmyNum", "getArmyMaxNum",
                         "getMaxTrainNum", "getMaxNumByArmyID" }) do
      local ok, v = pcall(function() return am[m](am, 12040005) end)
      if ok and v ~= nil then out["armyID:" .. m] = tostring(v) end
    end
  end)
  pcall(function()
    local pm = playerModel()
    local methods = { "getArmyLimit", "getMaxArmy", "getArmyCapacity",
                      "getMaxArmyNum", "getTili", "getTiliMax", "getTiliLimit" }
    for _, m in ipairs(methods) do
      local ok, v = pcall(function() return pm[m](pm) end)
      if ok and v ~= nil then out["player:" .. m] = tostring(v) end
    end
  end)
  local kv = {}
  for k, v in pairs(out) do
    table.insert(kv, string.format('"%s":"%s"', tostring(k), tostring(v)))
  end
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/army_model.json", "w")
  if f then
    f:write("{" .. table.concat(kv, ",") .. "}")
    f:close()
  end
  log('dumpArmyModel: ' .. tostring(#kv))
end


-- Выводит в лог состояние тренировки.
function dumpTrainState()   -- глобальная
  local out = {}
  pcall(function()
    local bm = xyd.ModelManager.get():loadModel(xyd.ModelType.BUILDING)
    local all = bm:getAllInfosByCategory()
    local methods = { "getTrainInfo", "getTrainQueue", "getTrainList", "getQueue",
                      "getEndTime", "getTrainEndTime", "getArmyID", "getArmyNum",
                      "getNum", "getMaxNum", "getTrainNum", "getStartTime",
                      "getResourceEnough", "getState", "getLevel",
                      "getTrainArmyID", "getArmyId", "getArmyid", "getTrainID",
                      "getTrainId", "getCurArmyID", "getCurArmyNum", "getCurNum",
                      "getTrainType", "getArmyType", "getSoldierID", "getSoldierId",
                      "getTableID", "getData" }
    for _, list in pairs(all or {}) do
      for _, info in ipairs(list or {}) do
        local id = 0
        pcall(function() id = tonumber(info:getID()) end)
        if id == 16 or id == 17 or id == 18 or id == 19 then
          local rec = { id = id }
          for _, m in ipairs(methods) do
            local ok, v = pcall(function() return info[m](info) end)
            if ok and v ~= nil then
              rec[m] = tostring(v)
            end
          end
          table.insert(out, rec)
        end
      end
    end
  end)
  local parts = {}
  for _, rec in ipairs(out) do
    local kv = {}
    for k, v in pairs(rec) do
      table.insert(kv, string.format('"%s":"%s"', tostring(k), tostring(v):gsub('"', "'")))
    end
    table.insert(parts, "{" .. table.concat(kv, ",") .. "}")
  end
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/train_state.json", "w")
  if f then
    f:write('{"buildings":[' .. table.concat(parts, ",") .. ']}')
    f:close()
  end
  log('dumpTrainState: ' .. tostring(#parts))
end



-- Выполняет сбор тренировку
function doCollectTrain(bid)   -- глобальная
  local b = tonumber(bid) or 16
  local names = { "finish_train_army_req", "collect_train_army_req", "collect_train_req",
                  "collect_soldier_req", "collect_train_army", "collect_soldier",
                  "collect_army_req", "collect_soldier_army_req" }
  for _, nm in ipairs(names) do
    local fn = nil
    pcall(function() fn = messages_pb[nm] end)
    if fn then
      local ok = pcall(function()
        local msg = fn()
        msg.building_id = b
        xyd.Backend.get():request(xyd.mid.COLLECT_TRAIN_ARMY, msg)
      end)
      log('TRAIN COLLECT: b=' .. tostring(b) .. ' via=' .. nm .. ' ok=' .. tostring(ok))
      if ok then return true end
    end
  end
  return false
end

TRAIN_LAST = TRAIN_LAST or { at = 0, errCode = 0, errAt = 0 }

TRAIN_PHASE = TRAIN_PHASE or "collect"
TRAIN_NEXT_AT = TRAIN_NEXT_AT or 0

-- Возвращает подпись юнита (название + уровень).
function armyLabel(armyID)   -- глобальная: название войск словами
  local nm, lv = nil, nil
  pcall(function() nm = xyd.tables.army:getName(armyID) end)
  pcall(function() lv = xyd.tables.army:getLevel(armyID) end)
  if nm and tostring(nm) ~= "" then
    local tr = _G.__ or _G._
    if type(tr) == "function" then pcall(function() nm = tr(nm) end) end
    local t = tostring(nm)
    if lv then t = t .. " T" .. tostring(lv) end
    return t
  end
  return "T" .. tostring(lv or "?")
end

-- Тик: тренировку
function doTrainTick(st)   -- глобальная
  if not botFlagExists() then return end
  if not st or st.train ~= true then return end
  if not gameReady() then return end
  local now = Time.time

  if TRAIN_PHASE == "train" then
    if (TRAIN_NEXT_AT or 0) > 0 and now < TRAIN_NEXT_AT then return end
  else
    if now - (TRAIN_LAST.at or 0) < 20 then return end
  end
  TRAIN_LAST.at = now

  local nowSrv = now
  pcall(function() nowSrv = tonumber(xyd.getServerTime()) or now end)
  local cfg = st.train_cfg or {}
  local msgs = {}

  -- фаза 1: собрать натренированное
  if TRAIN_PHASE == "collect" then
    local collected = 0
    TRAIN_COLLECTED = {}
    for _, bid in ipairs({ 16, 17, 18, 19 }) do
      local bc = cfg[bid] or {}
      if bc.enabled then
        local ts = getTrainState(bid)
        if ts and (ts.num or 0) > 0 and ((ts.endTime or 0) - nowSrv) <= 0 then
          local okC = doCollectTrain(bid)
          TRAIN_COLLECTED[bid] = true
          local nm = armyLabel(ts.armyID or 0)
          collected = collected + 1
          table.insert(msgs, barrackName(bid) .. ': ' .. T('status.train.collected', ts.num, nm)
            .. (okC and '' or ' (ошибка)'))
        end
      end
    end
    if collected > 0 then
      TRAIN_PHASE = "train"
      TRAIN_NEXT_AT = now + 3
      saveStatus('train', true, table.concat(msgs, '\n'), 'running')
      log('TRAIN: collected=' .. tostring(collected) .. ', train in 3s')
      return
    end
    TRAIN_PHASE = "train"
  end

  -- фаза 2: тренировка по настройкам
  local stRank = 0   -- 0 idle, 1 ждём, 2 пропуск, 3 отправлено, 4 ошибка
  for _, bid in ipairs({ 16, 17, 18, 19 }) do
    local bc = cfg[bid] or {}
    if bc.enabled then
      local collectedNow = TRAIN_COLLECTED and TRAIN_COLLECTED[bid]
      local ts = getTrainState(bid)
      if (not collectedNow) and ts and (ts.num or 0) > 0 then
        local left = (ts.endTime or 0) - nowSrv
        if left > 120 then
          stRank = math.max(stRank, 2)
          table.insert(msgs, barrackName(bid) .. ': ' .. T('status.train.skipped', ts.num, fmtTime(left)))
        else
          stRank = math.max(stRank, 1)
          table.insert(msgs, barrackName(bid) .. ': ' .. T('status.train.waiting', ts.num, fmtTime(left)))
        end
      else
        local cat = 201
        if bid == 17 then cat = 202 elseif bid == 18 then cat = 204 elseif bid == 19 then cat = 203 end
        local lv = tonumber(bc.level) or 1
        local armyID = 12000000 + (cat - 200) * 10000 + lv
        local num = tonumber(bc.num) or 100
        local ok = pcall(function()
          local msg = messages_pb.train_army_req()
          msg.building_id = bid
          msg.army_id = armyID
          msg.army_num = num
          xyd.Backend.get():request(xyd.mid.TRAIN_ARMY, msg)
        end)
        if ok then
          stRank = math.max(stRank, 3)
          table.insert(msgs, barrackName(bid) .. ': ' .. T('status.train.sent', armyLabel(armyID), num))
          log('TRAIN: b=' .. tostring(bid) .. ' army=' .. tostring(armyID)
              .. ' (' .. armyLabel(armyID) .. ') num=' .. tostring(num))
        else
          stRank = math.max(stRank, 4)
          table.insert(msgs, barrackName(bid) .. ': ' .. T('status.train.error'))
        end
      end
    end
  end

  TRAIN_PHASE = "collect"
  TRAIN_NEXT_AT = 0
  local text = table.concat(msgs, '\n')
  if #text == 0 then text = T('status.train.nothing') end
  if stRank >= 4 then
    saveStatus('train', false, text, 'error')
  elseif stRank >= 3 then
    saveStatus('train', true, text, 'success')
  elseif stRank >= 2 then
    saveStatus('train', true, text, 'success')    -- ожидание > 2 мин — не ошибка
  elseif stRank >= 1 then
    saveStatus('train', true, text, 'running')    -- ждём = синий
  else
    saveStatus('train', true, text, 'success')
  end
  log('TRAIN: done (phase=train, rank=' .. tostring(stRank) .. ')')
end

-- Тик мода: выполняет функции бота.
-- ===== ЛОКАЛИЗАЦИЯ СТАТУСОВ =====
LANG = LANG or 'ru'

STR = {
  ru = {
    ['status.criminal.marching']  = 'марш отправлен',
    ['status.criminal.none']      = 'нет целей',
    ['status.criminal.no_energy'] = 'нет энергии %s/%s',
    ['status.criminal.no_troops'] = 'нет свободных войск',
    ['status.criminal.no_troops_f1'] = 'нет свободных войск (формирование 1)',
    ['status.criminal.timeout']   = 'поиск не ответил (таймаут)',
    ['status.criminal.vip']       = 'VIP не активен — поиск невозможен',
    ['status.mining.timeout']     = 'поиск не ответил (таймаут)',
    ['status.mining.no_lines']    = 'нет свободных линий марша',
    ['status.mining.no_point']    = 'нет точки: %s %s уровня',
    ['status.mining.vip']         = 'VIP не активен — поиск невозможен',
    ['status.mining.searching']   = 'поиск: %s ур.%s…',
    ['status.collect.done']       = 'собрано: %s зданий',
    ['status.collect.nothing']    = 'нечего собирать',
    ['status.train.collected']    = 'собрано %d %s',
    ['status.train.busy']         = 'занято %d · окончание через %s',
    ['status.train.waiting']      = 'занято %d · окончание через %s · ждём',
    ['status.train.skipped']      = 'занято %d · окончание через %s (> 2 мин) · пропуск',
    ['status.train.sent']         = 'трен. %s x%d',
    ['status.train.error']        = 'ошибка отправки',
    ['status.train.nothing']      = 'нечего делать',
    ['status.plantation.sell']     = 'продаю цветы: продано %d',
    ['status.plantation.sell_err'] = 'цветы не продаются',
    ['status.plantation.loading']  = 'запрашиваю данные сада…',
    ['status.plantation.free']     = 'получаю бесплатные семена…',
    ['status.plantation.ripening'] = 'ждём созревания (%s)',
    ['status.plantation.err_info'] = 'не удалось получить данные сада',
    ['status.plantation.skip_ripe'] = 'до созревания осталось %s — больше 2 мин, пропускаем',
    ['status.plantation.harvest']  = 'собрано участков: %d',
    ['status.plantation.harvest_list'] = 'собрано: %s',
    ['status.plantation.plant_list']   = 'посажено: %s',
    ['status.plantation.sell_list']    = 'продано: %s',
    ['status.plantation.sell_wait']    = 'продаю цветы…',
    ['status.plantation.steal_list']    = 'кража: запрашиваю список игроков…',
    ['status.plantation.steal_look']    = 'кража: смотрю сад…',
    ['status.plantation.steal_progress']= 'украдено: %s · сегодня %d/10',
    ['status.plantation.steal_done']    = 'украдено: %s · сегодня %d/10',
    ['status.plantation.steal_nothing'] = 'кража: нечего воровать',
    ['status.plantation.steal_limit']   = 'кража: сегодня украдено %d/10 — лимит',
    ['status.plantation.steal_limit_line'] = 'кража: сегодня украдено %d/10 — лимит исчерпан',
    ['status.plantation.steal_err']     = 'кража: ошибка',
    ['status.island_like.limit']    = 'лайки: сегодня %d/%d — лимит исчерпан',
    ['status.island_like.nothing']  = 'лайки: нечего лайкать',
    ['status.island_like.progress'] = 'лайки: ставлю игроку %d (%d/3) · сегодня %d/%d',
    ['status.island_like.no_model'] = 'лайки: нет данных острова',
    ['status.island_like.err']      = 'лайки: ошибка',
    ['status.island_like.loading']  = 'лайки: запрашиваю рейтинг…',
    ['status.daily_rewards.nothing']  = 'награды: нечего забирать (очки %d, забрано %d/%d)',
    ['status.daily_rewards.claim']    = 'награды: забираю за %d очков (доступно %d, очки %d)',
    ['status.daily_rewards.no_model'] = 'награды: нет данных',
    ['status.daily_rewards.loading']  = 'награды: запрашиваю данные…',
    ['status.daily_rewards.err']      = 'награды: ошибка',
    ['status.daily_rewards.stuck']    = 'награды: не удалось забрать за %d очков',
    ['status.timing_reward.wait']     = 'малышка: следующая награда через %s',
    ['status.timing_reward.claim']    = 'малышка: забираю награду…',
    ['status.timing_reward.no_model'] = 'малышка: нет данных',
    ['status.timing_reward.err']      = 'малышка: ошибка',
    ['status.timing_reward.stuck']    = 'малышка: не удалось забрать награду',
    ['status.black_market.nothing']  = 'чёрный рынок: бесплатные обмены закончились (сегодня %d)',
    ['status.black_market.visit_limit'] = 'чёрный рынок: лимит за заход (%d обменов) — стоп',
    ['status.black_market.full']     = 'чёрный рынок: лимит на сегодня исчерпан (обменов %d)',
    ['status.black_market.claim']    = 'чёрный рынок: обмен «%s» (бесплатно осталось %d, сегодня %d)',
    ['status.black_market.no_model'] = 'чёрный рынок: нет данных',
    ['status.black_market.loading']  = 'чёрный рынок: запрашиваю данные…',
    ['status.black_market.err']      = 'чёрный рынок: ошибка',
    ['status.sign.already']   = 'отметился сегодня (день %d)',
    ['status.sign.claim']     = 'отмечаюсь (день %d)…',
    ['status.sign.loading']   = 'отметка: запрашиваю данные…',
    ['status.sign.no_model']  = 'отметка: нет данных',
    ['status.sign.err']       = 'отметка: ошибка',
    ['status.prison.loading']   = 'тюрьма: запрашиваю данные…',
    ['status.prison.no_model']  = 'тюрьма: нет данных',
    ['status.prison.assign']    = 'тюрьма: назначаю войска (формирование %s)…',
    ['status.prison.no_troops'] = 'тюрьма: в формировании %s нет войск',
    ['status.prison.no_heroes'] = 'тюрьма: нет свободных героев',
    ['status.prison.no_battle'] = 'тюрьма: войска не назначены',
    ['status.prison.sweep']     = 'тюрьма: зачистка до уровня %s (Тили %s)…',
    ['status.prison.sweep_na']  = 'тюрьма: зачистка недоступна',
    ['status.prison.buff_skip'] = 'тюрьма: баффы не беру (пропуск)…',
    ['status.prison.fight']     = 'тюрьма: бой · сложность %s · уровень %s',
    ['status.prison.next_layer']= 'тюрьма: следующий уровень…',
    ['status.prison.lost']      = 'тюрьма: поражение — остановлено (уровень %s)',
    ['status.prison.battle_fail'] = 'тюрьма: бой не запустился',
    ['status.prison.all_clear'] = 'тюрьма: всё пройдено (уровень %s)',
    ['status.prison.err']       = 'тюрьма: ошибка',
    ['status.prison.start_layer'] = 'тюрьма: начинаю новый слой…',
    ['status.prison.form_auto'] = 'как в игре',
    ['status.prison.diff1']     = 'Простой',
    ['status.prison.diff2']     = 'Средний',
    ['status.prison.diff3']     = 'Сложный',


    ['status.city_buff.active']       = 'есть (%s)',
    ['status.city_buff.none']         = 'нет',
    ['status.city_buff.no_gold']      = 'недостаточно золота',
    ['status.active_skills.loading']   = 'навыки: запрашиваю данные…',
    ['status.active_skills.none']      = 'навыки: не выбраны',
    ['status.active_skills.no_model']  = 'навыки: нет данных',
    ['status.active_skills.wait']      = 'навыки: жду ответа…',
    ['status.active_skills.use']       = 'навыки: использую %s',
    ['status.active_skills.done']      = 'навыки: использованы (%s)',
    ['status.active_skills.cd']        = 'навыки: на перезарядке',
    ['status.active_skills.cd_list']   = 'на перезарядке: %s',
    ['status.active_skills.err']       = 'навыки: ошибка',
    ['status.gems.loading']           = 'самоцветы: загружаю…',
    ['status.gems.wait']              = 'самоцветы: жду ответа…',
    ['status.gems.collect']           = 'самоцветы: забираю готовые…',
    ['status.gems.fill']              = 'самоцветы: ставлю в очередь (%d/%d)…',
    ['status.gems.full']              = 'самоцветы: очередь заполнена (%d/%d)',
    ['status.gems.no_item']           = 'самоцветы: нечего производить',
    ['status.gems.no_model']          = 'самоцветы: нет данных',
    ['status.gems.err']               = 'самоцветы: ошибка',
    ['status.city_buff.idle']         = 'бонус базы: нечего делать',
    ['status.city_buff.activating']   = 'бонус базы: активирую…',
    ['status.city_buff.buying']       = 'бонус базы: покупаю за золото…',
    ['status.city_buff.buy_fail']     = 'бонус базы: не удалось купить за золото',
    ['status.city_buff.shield_ok']    = 'щит: есть (%s)',
    ['status.city_buff.shield_none']  = 'щит: нет',
    ['status.city_buff.robbery_ok']   = 'скорость грабежа: есть (%s)',
    ['status.city_buff.robbery_none'] = 'скорость грабежа: нет',
    ['status.city_buff.no_item']      = 'бонус базы: нет предмета',
    ['status.city_buff.err']          = 'бонус базы: ошибка активации',
    ['status.city_buff.shield.active'] = 'щит: есть (%s)',
    ['status.city_buff.shield.none'] = 'щит: нет',
    ['status.city_buff.shield.activating'] = 'щит: активирую…',
    ['status.city_buff.shield.buying'] = 'щит: покупаю за золото…',
    ['status.city_buff.shield.no_gold'] = 'щит: недостаточно золота',
    ['status.city_buff.shield.buy_fail'] = 'щит: не удалось купить за золото',
    ['status.city_buff.shield.err'] = 'щит: ошибка активации',
    ['status.city_buff.shield.no_item'] = 'щит: нет предмета',
    ['status.city_buff.robbery.active'] = 'скорость грабежа: есть (%s)',
    ['status.city_buff.robbery.none'] = 'скорость грабежа: нет',
    ['status.city_buff.robbery.activating'] = 'скорость грабежа: активирую…',
    ['status.city_buff.robbery.buying'] = 'скорость грабежа: покупаю за золото…',
    ['status.city_buff.robbery.no_gold'] = 'скорость грабежа: недостаточно золота',
    ['status.city_buff.robbery.buy_fail'] = 'скорость грабежа: не удалось купить за золото',
    ['status.city_buff.robbery.err'] = 'скорость грабежа: ошибка активации',
    ['status.city_buff.robbery.no_item'] = 'скорость грабежа: нет предмета',
    ['status.plantation.buy_list']     = 'куплено: %s · очков осталось %d',
    ['status.plantation.plant']    = 'посажено: %d',
    ['status.plantation.no_seeds'] = 'нет семян',
    ['status.plantation.err_seeds'] = 'ошибка: нет семян',
    ['status.plantation.done']     = 'всё сделано',
    ['status.plantation.idle']     = 'нечего делать: всё сделано',
    ['status.plantation.summary']  = 'собрано: %d · посажено: %d · продано: %d · куплено: %d',
    ['status.plantation.no_money'] = 'не хватает очков сада',
    ['status.plantation.bought']   = 'куплено %d · остаток очков %d',
    ['status.vip.signed_before']  = 'VIP очки собраны ранее (серия %s дн.)',
    ['status.vip.active_renew_unconfirmed'] = 'VIP активен %s (продление не подтверждено)',
    ['status.criminal.formation_wait'] = 'ждём формирования %s…',
    ['status.vip.signed_days']    = 'VIP очки собраны (серия %s дн.)',
    ['status.vip.active_time']    = 'VIP активен на %s',
    ['status.vip.renewed']        = 'VIP продлён: активен %s',
    ['status.buffs.sent_list']    = 'отправлено %s усилений, ждём подтверждения',
    ['status.clan.not_in']        = 'не в клане',
    ['status.clan.no_data']       = 'нет данных альянса',
    ['status.clan.no_recommended']= 'нет рекомендованных инвестиций',
    ['status.clan.loading']       = 'получаю данные клана…',
    ['status.clan.invest_sent']   = 'инвестиции: отправлено %s, ждём',
    ['status.clan.invest_done']   = 'выполнено: инвестиций %s',
    ['status.clan.no_res']        = 'нет ресурсов для инвестирования',
    ['status.clan.investing']     = 'инвестирую (тип %s), всего %s',
    ['status.clan.invest_err']    = 'ошибка отправки инвестиции',
    ['status.clan.joint_none']    = 'нет совместных заданий',
    ['status.clan.joint_loading'] = 'получаю совместные задания…',
    ['status.clan.joint_done']    = 'совместные задания: выполнено действий %s',
    ['status.clan.no_treasure']   = 'нет данных сокровищ альянса',
    ['status.clan.help_none']     = 'помощь клану: нечего помогать',
    ['status.clan.help_loading']  = 'помощь клану: получаю список…',
    ['status.clan.help_done']     = 'помощь клану: выполнено (%s)',
    ['status.clan.help_doing']    = 'помощь клану: помогаю (%s)',
    ['status.clan.gifts_none']    = 'подарки клана: нечего забирать',
    ['status.clan.gifts_loading'] = 'подарки клана: проверяю склад…',
    ['status.clan.gifts_done']    = 'подарки клана: забрано %s',
    ['status.buffs.partial']      = 'частично: усилено %s\nне хватило:\n%s',
    ['status.buffs.no_items']     = 'не хватает предметов:\n%s',
    ['status.buffs.all']          = 'все выбранные здания уже усилены',
    ['status.buffs.done']         = 'выполнено: усилено зданий %s',
    ['status.buffs.waiting']      = 'отправлено %s, ждём подтверждения',
    ['status.vip.signing']        = 'собираю VIP очки…',
    ['status.vip.renew_wait']     = 'продление VIP: ждём подтверждения',
    ['status.vip.renewing']       = 'продлеваю VIP на %s…',

  },
  en = {
    ['status.criminal.marching']  = 'march sent',
    ['status.criminal.none']      = 'no targets',
    ['status.criminal.no_energy'] = 'no energy %s/%s',
    ['status.criminal.no_troops'] = 'no free troops',
    ['status.criminal.no_troops_f1'] = 'no free troops (formation 1)',
    ['status.criminal.timeout']   = 'search got no response (timeout)',
    ['status.criminal.vip']       = 'VIP is not active — search unavailable',
    ['status.mining.timeout']     = 'search got no response (timeout)',
    ['status.mining.no_lines']    = 'no free march lines',
    ['status.mining.no_point']    = 'no point: %s lvl %s',
    ['status.mining.vip']         = 'VIP is not active — search unavailable',
    ['status.mining.searching']   = 'searching: %s lvl %s…',
    ['status.collect.done']       = 'collected: %s buildings',
    ['status.collect.nothing']    = 'nothing to collect',
    ['status.train.collected']    = 'collected %d %s',
    ['status.train.busy']         = 'busy %d · finishes in %s',
    ['status.train.waiting']      = 'busy %d · finishes in %s · waiting',
    ['status.train.skipped']      = 'busy %d · finishes in %s (> 2 min) · skipped',
    ['status.train.sent']         = 'training %s x%d',
    ['status.train.error']        = 'send failed',
    ['status.train.nothing']      = 'nothing to do',
    ['status.plantation.sell']     = 'selling flowers: %d sold',
    ['status.plantation.sell_err'] = 'flowers not sold',
    ['status.plantation.loading']  = 'loading garden data…',
    ['status.plantation.free']     = 'collecting free seeds…',
    ['status.plantation.ripening'] = 'ripening (%s)',
    ['status.plantation.err_info'] = 'failed to get garden data',
    ['status.plantation.skip_ripe'] = '%s left to ripen — over 2 min, skipping',
    ['status.plantation.harvest']  = 'harvested plots: %d',
    ['status.plantation.harvest_list'] = 'harvested: %s',
    ['status.plantation.plant_list']   = 'planted: %s',
    ['status.plantation.sell_list']    = 'sold: %s',
    ['status.plantation.sell_wait']    = 'selling flowers…',
    ['status.plantation.steal_list']    = 'steal: requesting player list…',
    ['status.plantation.steal_look']    = 'steal: checking garden…',
    ['status.plantation.steal_progress']= 'stolen: %s · today %d/10',
    ['status.plantation.steal_done']    = 'stolen: %s · today %d/10',
    ['status.plantation.steal_nothing'] = 'steal: nothing to steal',
    ['status.plantation.steal_limit']   = 'steal: %d/10 today — limit',
    ['status.plantation.steal_limit_line'] = 'steal: %d/10 today — limit reached',
    ['status.plantation.steal_err']     = 'steal: error',
    ['status.island_like.limit']    = 'likes: %d/%d today — limit reached',
    ['status.island_like.nothing']  = 'likes: nothing to like',
    ['status.island_like.progress'] = 'likes: player %d (%d/3) · today %d/%d',
    ['status.island_like.no_model'] = 'likes: no island data',
    ['status.island_like.err']      = 'likes: error',
    ['status.island_like.loading']  = 'likes: requesting rank list…',
    ['status.daily_rewards.nothing']  = 'rewards: nothing to claim (points %d, claimed %d/%d)',
    ['status.daily_rewards.claim']    = 'rewards: claiming %d points (%d available, points %d)',
    ['status.daily_rewards.no_model'] = 'rewards: no data',
    ['status.daily_rewards.loading']  = 'rewards: requesting data…',
    ['status.daily_rewards.err']      = 'rewards: error',
    ['status.daily_rewards.stuck']    = 'rewards: failed to claim %d points',
    ['status.timing_reward.wait']     = 'girl: next reward in %s',
    ['status.timing_reward.claim']    = 'girl: claiming reward…',
    ['status.timing_reward.no_model'] = 'girl: no data',
    ['status.timing_reward.err']      = 'girl: error',
    ['status.timing_reward.stuck']    = 'girl: failed to claim reward',
    ['status.black_market.nothing']  = 'black market: no free trades left (today %d)',
    ['status.black_market.visit_limit'] = 'black market: per-visit limit (%d exchanges) — stop',
    ['status.black_market.full']     = 'black market: daily limit reached (trades %d)',
    ['status.black_market.claim']    = 'black market: exchanging "%s" (free left %d, today %d)',
    ['status.black_market.no_model'] = 'black market: no data',
    ['status.black_market.loading']  = 'black market: requesting data…',
    ['status.black_market.err']      = 'black market: error',
    ['status.sign.already']   = 'signed in today (day %d)',
    ['status.sign.claim']     = 'signing in (day %d)…',
    ['status.sign.loading']   = 'sign-in: requesting data…',
    ['status.sign.no_model']  = 'sign-in: no data',
    ['status.sign.err']       = 'sign-in: error',
    ['status.prison.loading']   = 'prison: requesting data…',
    ['status.prison.no_model']  = 'prison: no data',
    ['status.prison.assign']    = 'prison: assigning troops (formation %s)…',
    ['status.prison.no_troops'] = 'prison: formation %s has no troops',
    ['status.prison.no_heroes'] = 'prison: no free heroes',
    ['status.prison.no_battle'] = 'prison: troops not assigned',
    ['status.prison.sweep']     = 'prison: sweeping to layer %s (stamina %s)…',
    ['status.prison.sweep_na']  = 'prison: sweep unavailable',
    ['status.prison.buff_skip'] = 'prison: skipping buffs…',
    ['status.prison.fight']     = 'prison: fight · %s · layer %s',
    ['status.prison.next_layer']= 'prison: next layer…',
    ['status.prison.lost']      = 'prison: defeat — stopped (layer %s)',
    ['status.prison.battle_fail'] = 'prison: battle did not start',
    ['status.prison.all_clear'] = 'prison: all cleared (layer %s)',
    ['status.prison.err']       = 'prison: error',
    ['status.prison.start_layer'] = 'prison: starting new layer…',
    ['status.prison.form_auto'] = 'game default',
    ['status.prison.diff1']     = 'Simple',
    ['status.prison.diff2']     = 'Medium',
    ['status.prison.diff3']     = 'Hard',


    ['status.plantation.buy_list']     = 'bought: %s · points left %d',
    ['status.plantation.plant']    = 'planted: %d',
    ['status.city_buff.active']       = 'active (%s)',
    ['status.city_buff.none']         = 'none',
    ['status.city_buff.no_gold']      = 'not enough gold',
    ['status.active_skills.loading']   = 'skills: loading...',
    ['status.active_skills.none']      = 'skills: none selected',
    ['status.active_skills.no_model']  = 'skills: no data',
    ['status.active_skills.wait']      = 'skills: waiting...',
    ['status.active_skills.use']       = 'skills: using %s',
    ['status.active_skills.done']      = 'skills: used (%s)',
    ['status.active_skills.cd']        = 'skills: on cooldown',
    ['status.active_skills.cd_list']   = 'on cooldown: %s',
    ['status.active_skills.err']       = 'skills: error',
    ['status.gems.loading']           = 'gems: loading...',
    ['status.gems.wait']              = 'gems: waiting...',
    ['status.gems.collect']           = 'gems: collecting finished...',
    ['status.gems.fill']              = 'gems: adding to queue (%d/%d)...',
    ['status.gems.full']              = 'gems: queue full (%d/%d)',
    ['status.gems.no_item']           = 'gems: nothing to produce',
    ['status.gems.no_model']          = 'gems: no data',
    ['status.gems.err']               = 'gems: error',
    ['status.city_buff.idle']         = 'base bonus: nothing to do',
    ['status.city_buff.activating']   = 'base bonus: activating...',
    ['status.city_buff.buying']       = 'base bonus: buying for gold...',
    ['status.city_buff.buy_fail']     = 'base bonus: could not buy for gold',
    ['status.city_buff.shield_ok']    = 'shield: active (%s)',
    ['status.city_buff.shield_none']  = 'shield: off',
    ['status.city_buff.robbery_ok']   = 'plunder speed: active (%s)',
    ['status.city_buff.robbery_none'] = 'plunder speed: off',
    ['status.city_buff.no_item']      = 'base bonus: no item',
    ['status.city_buff.err']          = 'base bonus: activation error',
    ['status.city_buff.shield.active'] = 'shield: active (%s)',
    ['status.city_buff.shield.none'] = 'shield: off',
    ['status.city_buff.shield.activating'] = 'shield: activating…',
    ['status.city_buff.shield.buying'] = 'shield: buying for gold…',
    ['status.city_buff.shield.no_gold'] = 'shield: not enough gold',
    ['status.city_buff.shield.buy_fail'] = 'shield: could not buy for gold',
    ['status.city_buff.shield.err'] = 'shield: activation error',
    ['status.city_buff.shield.no_item'] = 'shield: no item',
    ['status.city_buff.robbery.active'] = 'plunder speed: active (%s)',
    ['status.city_buff.robbery.none'] = 'plunder speed: off',
    ['status.city_buff.robbery.activating'] = 'plunder speed: activating…',
    ['status.city_buff.robbery.buying'] = 'plunder speed: buying for gold…',
    ['status.city_buff.robbery.no_gold'] = 'plunder speed: not enough gold',
    ['status.city_buff.robbery.buy_fail'] = 'plunder speed: could not buy for gold',
    ['status.city_buff.robbery.err'] = 'plunder speed: activation error',
    ['status.city_buff.robbery.no_item'] = 'plunder speed: no item',
    ['status.plantation.no_seeds'] = 'no seeds',
    ['status.plantation.err_seeds'] = 'error: no seeds',
    ['status.plantation.done']     = 'all done',
    ['status.plantation.idle']     = 'nothing to do: all done',
    ['status.plantation.summary']  = 'harvested: %d · planted: %d · sold: %d · bought: %d',
    ['status.plantation.no_money'] = 'not enough garden points',
    ['status.plantation.bought']   = 'bought %d · points left %d',
    ['status.vip.signed_before']  = 'VIP points collected earlier (streak %s days)',
    ['status.vip.active_renew_unconfirmed'] = 'VIP active %s (renewal not confirmed)',
    ['status.criminal.formation_wait'] = 'waiting for formation %s…',
    ['status.vip.signed_days']    = 'VIP points collected (streak %s days)',
    ['status.vip.active_time']    = 'VIP active %s',
    ['status.vip.renewed']        = 'VIP renewed: active %s',
    ['status.buffs.sent_list']    = 'sent %s boosts, waiting for confirmation',
    ['status.clan.not_in']        = 'not in a clan',
    ['status.clan.no_data']       = 'no alliance data',
    ['status.clan.no_recommended']= 'no recommended investments',
    ['status.clan.loading']       = 'loading clan data…',
    ['status.clan.invest_sent']   = 'investments: sent %s, waiting',
    ['status.clan.invest_done']   = 'done: investments %s',
    ['status.clan.no_res']        = 'no resources to invest',
    ['status.clan.investing']     = 'investing (type %s), total %s',
    ['status.clan.invest_err']    = 'investment send failed',
    ['status.clan.joint_none']    = 'no joint tasks',
    ['status.clan.joint_loading'] = 'loading joint tasks…',
    ['status.clan.joint_done']    = 'joint tasks: actions done %s',
    ['status.clan.no_treasure']   = 'no alliance treasure data',
    ['status.clan.help_none']     = 'clan help: nothing to help with',
    ['status.clan.help_loading']  = 'clan help: loading list…',
    ['status.clan.help_done']     = 'clan help: done (%s)',
    ['status.clan.help_doing']    = 'clan help: helping (%s)',
    ['status.clan.gifts_none']    = 'clan gifts: nothing to collect',
    ['status.clan.gifts_loading'] = 'clan gifts: checking storage…',
    ['status.clan.gifts_done']    = 'clan gifts: collected %s',
    ['status.buffs.partial']      = 'partial: boosted %s\nmissing:\n%s',
    ['status.buffs.no_items']     = 'missing items:\n%s',
    ['status.buffs.all']          = 'all selected buildings are already boosted',
    ['status.buffs.done']         = 'done: boosted buildings %s',
    ['status.buffs.waiting']      = 'sent %s, waiting for confirmation',
    ['status.vip.signing']        = 'collecting VIP points…',
    ['status.vip.renew_wait']     = 'VIP renewal: waiting for confirmation',
    ['status.vip.renewing']       = 'renewing VIP for %s…',

  },
}

-- Возвращает текст статуса на текущем языке (LANG): T('key', ...)
function T(key, ...)
  local tbl = STR[LANG] or STR.ru
  local v = tbl[key] or (STR.ru[key] or key)
  if select('#', ...) > 0 then
    local ok, res = pcall(string.format, v, ...)
    if ok then return res end
  end
  return v
end

-- ================= ПЛАНТАЦИЯ (сад) =================
GARDEN_SCORE = GARDEN_SCORE or nil
GARDEN_FREE = GARDEN_FREE or nil
GARDEN_LUCKY = GARDEN_LUCKY or nil
GARDEN_LIST = GARDEN_LIST or {}
GARDEN_BUY_TIMES = GARDEN_BUY_TIMES or {}
GARDEN_BUY_NUM = GARDEN_BUY_NUM or 10
GARDEN_SELL_PENDING = nil
GARDEN_INFO_AT = GARDEN_INFO_AT or 0
GARDEN_DENIED = GARDEN_DENIED or {}
GARDEN_DONE = GARDEN_DONE or {}
GARDEN_LAST_AT = GARDEN_LAST_AT or 0
GARDEN_SEED_IDS = { 21055375, 21055376, 21055383, 21055384, 21055385 }
-- цветы, НУЖНЫЕ для бафов — никогда не продавать
GARDEN_KEEP = { [21056273] = true, [21056274] = true, [21056275] = true,
                [21056276] = true, [21056277] = true, [21056278] = true }
-- остальные цветы (можно продавать): весь диапазон семян/цветов
GARDEN_SELL = { 21055386, 21055387, 21055388, 21055389, 21055390 }
GARDEN_SELL_LAST = GARDEN_SELL_LAST or 0
GARDEN_SELL_DENIED = GARDEN_SELL_DENIED or {}
GARDEN_SELL_DONE = GARDEN_SELL_DONE or false
GARDEN_STATS = GARDEN_STATS or { harv = {}, plant = {}, sell = {}, buy = {}, err = false }
GARDEN_STATUS_AT = GARDEN_STATUS_AT or 0
GARDEN_STATUS_TEXT = GARDEN_STATUS_TEXT or ''
GARDEN_STATUS_STATE = GARDEN_STATUS_STATE or ''
GARDEN_CHILD_STATUS = GARDEN_CHILD_STATUS or {}
GARDEN_STOLEN = GARDEN_STOLEN or 0            -- украдено сегодня (из base_info.stolen_num)
GARDEN_STEAL_MEMBER = GARDEN_STEAL_MEMBER or nil
GARDEN_STEAL_AT = GARDEN_STEAL_AT or 0
GARDEN_STEAL_DONE = GARDEN_STEAL_DONE or {}   -- обработанные игроки в проходе
GARDEN_STEAL_STATS = GARDEN_STEAL_STATS or {} -- имена украденных за проход
GARDEN_STEAL_TRIES = GARDEN_STEAL_TRIES or 0

function onGardenInfo(event)
  pcall(function()
    local pp = event and event.params
    if pp then
    end
  end)
  pcall(function()
    local p = event and event.params
    if not p then return end
    local base = p.base_info or {}
    GARDEN_FREE = base.free_seed
    GARDEN_LUCKY = tonumber(base.lucky_seed) or GARDEN_LUCKY
    GARDEN_SCORE = tonumber(base.shop_score) or GARDEN_SCORE
    GARDEN_STOLEN = tonumber(base.stolen_num) or GARDEN_STOLEN
    GARDEN_LIST = {}
    for _, it in pairs(p.list or {}) do
      local did = tonumber(it.district_id) or tonumber(it[1])
      if did and did > 0 then
        table.insert(GARDEN_LIST, {
          district_id = did,
          seed_id = tonumber(it.seed_id) or 0,
          end_time = tonumber(it.end_time) or 0,
        })
      end
    end
    GARDEN_INFO_TRIES = 0
    GARDEN_INFO_GOT = true
    GARDEN_BUY_TIMES = {}
    for _, b in pairs(p.buy_times_info or {}) do
      local sid = tonumber(b.shop_id)
      local n = tonumber(b.buy_times)
      if sid then GARDEN_BUY_TIMES[sid] = n or 0 end
    end
  end)
end

function onFreeSeed(event)
  pcall(function()
    GARDEN_FREE = false
  end)
end

GARDEN_INFO_TRIES = GARDEN_INFO_TRIES or 0
GARDEN_INFO_GOT = GARDEN_INFO_GOT or false
local function gardenRequestInfo()
  if Time.time - GARDEN_INFO_AT < 3 then return end
  GARDEN_INFO_AT = Time.time
  GARDEN_INFO_TRIES = GARDEN_INFO_TRIES + 1
  pcall(function()
    local msg = messages_pb.get_garden_info_req()
    xyd.Backend.get():request(xyd.mid.GET_GARDEN_INFO, msg)
  end)
end

local function gardenLimit(shop_id)
  local lim = 0
  pcall(function()
    local t = xyd.tables.cityGardenShop
    -- 1) метод
    local ok, v = pcall(function() return t:getTotalLimit(shop_id) end)
    if ok and v then lim = tonumber(v) or 0 end
    -- 2) поле totalLimit_ (таблица id->limit)
    if lim == 0 and type(t.totalLimit_) == 'table' then
      local x = t.totalLimit_[shop_id]
      if x then lim = tonumber(x) or 0 end
    end
    -- 3) лимит из модели (если есть)
    if lim == 0 then
      local mm = xyd.ModelManager.get()
      local mdl = mm:loadModel(xyd.ModelType.PLANTATION_SHOP)
      if mdl and type(mdl.itemInfos_) == 'table' then
        local it = mdl.itemInfos_[shop_id]
        if it then
          local ok3, l3 = pcall(function() return it:getTotalLimit() end)
          if ok3 and l3 then lim = tonumber(l3) or 0 end
        end
      end
    end
  end)
  return lim
end

local function gardenPrice(shop_id)
  local pr = 0
  pcall(function()
    local t = xyd.tables.cityGardenShop
    local ok, v = pcall(function() return t:getPriceScore(shop_id) end)
    if ok and v then pr = tonumber(v) or 0 end
  end)
  return pr
end

-- семя -> цветок (для названий при сборе)
GARDEN_SEED_FLOWER = {
  [21055375] = 21055386, [21055376] = 21055387, [21055383] = 21055388,
  [21055384] = 21055389, [21055385] = 21055390,
}

GARDEN_ALL = { 8001, 8002, 8003, 8004 }

local function itemName(item_id)
  local nm = ''
  pcall(function()
    local t = xyd.tables.item
    local v = t:getName(item_id)
    if v then
      local tr = nil
      pcall(function() tr = __(v) end)
      nm = tostring(tr or v)
    end
  end)
  if nm == '' then nm = tostring(item_id) end
  return nm
end

local function shopName(shop_id)
  local nm = ''
  pcall(function()
    local t = xyd.tables.cityGardenShop
    local v = t:getName(shop_id)
    if v then
      local tr = nil
      pcall(function() tr = __(v) end)
      nm = tostring(tr or v)
    end
  end)
  if nm == '' then
    pcall(function()
      local t = xyd.tables.cityGardenShop
      local para = t:getPara(shop_id)
      if type(para) == 'table' and para[1] then nm = itemName(para[1]) end
    end)
  end
  if nm == '' then nm = tostring(shop_id) end
  return nm
end

local function gardenStatusText(stt)
  local parts = {}
  if #stt.harv > 0 then
    table.insert(parts, T('status.plantation.harvest_list', table.concat(stt.harv, ', ')))
  end
  if #stt.plant > 0 then
    table.insert(parts, T('status.plantation.plant_list', table.concat(stt.plant, ', ')))
  end
  if #stt.sell > 0 then
    table.insert(parts, T('status.plantation.sell_list', table.concat(stt.sell, ', ')))
  end
  if #stt.buy > 0 then
    table.insert(parts, T('status.plantation.buy_list', table.concat(stt.buy, ', '), GARDEN_SCORE or 0))
  end
  if #parts == 0 then return T('status.plantation.idle') end
  return table.concat(parts, '\n')
end

function gardenSaveStatus(ok, text, state)
  local t = Time.time
  local st = state or (ok and 'success' or 'error')
  if text ~= GARDEN_STATUS_TEXT or st ~= GARDEN_STATUS_STATE
     or t - (GARDEN_STATUS_AT or 0) >= 5 then
    GARDEN_STATUS_AT = t
    GARDEN_STATUS_TEXT = text
    GARDEN_STATUS_STATE = st
    saveStatus('plantation', ok, text, st)
  end
end

function gardenChildStatus(key, ok, text, state)
  local t = Time.time
  local st = state or (ok and 'success' or 'error')
  local c = GARDEN_CHILD_STATUS[key]
  if not c or text ~= c.text or st ~= c.state or t - (c.at or 0) >= 5 then
    GARDEN_CHILD_STATUS[key] = { at = t, text = text, state = st }
    saveStatus(key, ok, text, st)
  end
end

ISLAND_LIKE_DONE = ISLAND_LIKE_DONE or {}
ISLAND_LIKE_ERR = ISLAND_LIKE_ERR or {}

function doIslandLikeTick(st)
  if not botFlagExists() then return end
  if not st or st.island_like ~= true then return end
  if not gameReady() then return end

  local mm = xyd.ModelManager.get()
  local mdl = mm:loadModel(xyd.ModelType.ISLAND)
  if not mdl then
    saveStatus('island_like', false, T('status.island_like.no_model'), 'error')
    return
  end

  local limit = tonumber(mdl.likeLimit_) or 10
  local today = tonumber(mdl.todayLikeTimes_) or 0
  if today >= limit then
    saveStatus('island_like', true, T('status.island_like.limit', today, limit), 'success')
    return
  end

  -- очередь: сначала указанные игроки, потом рейтинг
  local queue = {}
  if st.island_like_mode == 'custom' then
    for _, id in ipairs(st.island_like_ids or {}) do table.insert(queue, id) end
  end
  local rl = mdl.rankList_
  local rl1 = rl and rl[1]
  if rl1 and type(rl1.rank_list) == 'table' then
    for _, v in pairs(rl1.rank_list) do
      local id = tonumber(v.id)
      if id then table.insert(queue, id) end
    end
  end

  -- есть ли рейтинг
  local hasRank = (rl1 and type(rl1.rank_list) == 'table' and next(rl1.rank_list) ~= nil)

  -- выбираем первого, кому ещё можно (до 3 в день), и кто не в ошибке
  local target = nil
  for _, id in ipairs(queue) do
    local c = ISLAND_LIKE_DONE[id] or 0
    if c < 3 and not ISLAND_LIKE_ERR[id] then target = id break end
  end
  if not target then
    -- указанные закончились, а рейтинга нет — просим
    if not hasRank then
      if Time.time - (ISLAND_RANK_AT or 0) > 3 then
        ISLAND_RANK_AT = Time.time
        local okR, errR = pcall(function()
          local msg = messages_pb.mafia_island_get_rank_list_req()
          msg.rank_type = 1
          xyd.Backend.get():request(xyd.mid.MAFIA_ISLAND_GET_RANK_LIST, msg)
        end)
        if okR then
          saveStatus('island_like', true, T('status.island_like.loading'), 'running')
        else
          saveStatus('island_like', false, T('status.island_like.err') .. ': ' .. tostring(errR), 'error')
        end
        return
      end
    end
    saveStatus('island_like', true, T('status.island_like.nothing'), 'success')
    return
  end

  local cnt = (ISLAND_LIKE_DONE[target] or 0) + 1
  local ok, err = pcall(function()
    local msg = messages_pb.mafia_island_like_other_req()
    msg.to_player_id = target
    xyd.Backend.get():request(xyd.mid.MAFIA_ISLAND_LIKE_OTHER, msg)
  end)
  if ok then
    ISLAND_LIKE_DONE[target] = cnt
    saveStatus('island_like', true, T('status.island_like.progress', target, cnt, today + 1, limit), 'running')
  else
    saveStatus('island_like', false, T('status.island_like.err') .. ': ' .. tostring(err), 'error')
  end
end


-- ===== ЕЖЕДНЕВНЫЕ НАГРАДЫ: забрать доступные по накопленным очкам =====
DAILY_REWARD_AT = DAILY_REWARD_AT or 0
DAILY_REWARD_POINT = DAILY_REWARD_POINT or nil
DAILY_REWARD_TRIES = DAILY_REWARD_TRIES or {}
DAILY_REWARD_FAIL = DAILY_REWARD_FAIL or {}
DAILY_REWARD_INFO_AT = DAILY_REWARD_INFO_AT or 0

function doDailyRewardsTick(st)
  if not botFlagExists() then return end
  if not st or st.rewards ~= true or st.daily_rewards ~= true then return end
  if not gameReady() then return end

  local mm = xyd.ModelManager.get()
  local mdl = mm:loadModel(xyd.ModelType.DAILYACTIVITY)
  if not mdl then
    saveStatus('daily_rewards', false, T('status.daily_rewards.no_model'), 'error')
    return
  end

  local state = mdl.rewardState_
  if not state or next(state) == nil then
    if Time.time - DAILY_REWARD_INFO_AT > 5 then
      DAILY_REWARD_INFO_AT = Time.time
      pcall(function()
        local msg = messages_pb.get_daily_mission_info_req()
        xyd.Backend.get():request(xyd.mid.GET_DAILY_MISSION_INFO, msg)
      end)
    end
    saveStatus('daily_rewards', true, T('status.daily_rewards.loading'), 'running')
    return
  end

  local now = Time.time
  for p, t in pairs(DAILY_REWARD_FAIL) do
    if now - t > 300 then DAILY_REWARD_FAIL[p] = nil end
  end

  local points = tonumber(mdl.points_) or 0
  local conf = mdl:getScoreConf(mdl) or {}
  local claimable = {}
  local collected = 0
  for i = 1, #conf do
    local v = tonumber(state[i])
    if v == -1 then
      collected = collected + 1
    elseif conf[i] <= points and not DAILY_REWARD_FAIL[conf[i]] then
      table.insert(claimable, conf[i])
    end
  end

  if #claimable == 0 then
    saveStatus('daily_rewards', true,
      T('status.daily_rewards.nothing', points, collected, #conf), 'success')
    return
  end

  local point = claimable[1]

  if now - DAILY_REWARD_AT < 2.5 then return end

  if DAILY_REWARD_POINT == point and (DAILY_REWARD_TRIES[point] or 0) >= 2 then
    DAILY_REWARD_FAIL[point] = now
    DAILY_REWARD_TRIES[point] = 0
    saveStatus('daily_rewards', false, T('status.daily_rewards.stuck', point), 'error')
    log('DAILY: не удалось забрать за ' .. tostring(point))
    return
  end

  DAILY_REWARD_AT = now
  DAILY_REWARD_POINT = point
  DAILY_REWARD_TRIES[point] = (DAILY_REWARD_TRIES[point] or 0) + 1

  local ok, err = pcall(function()
    local msg = messages_pb.get_daily_mission_reward_req()
    msg.point = point
    xyd.Backend.get():request(xyd.mid.GET_DAILY_MISSION_REWARD, msg)
  end)
  if ok then
    saveStatus('daily_rewards', true,
      T('status.daily_rewards.claim', point, #claimable, points), 'running')
    log('DAILY: claim point=' .. tostring(point) .. ' available=' .. #claimable .. ' points=' .. points)
  else
    saveStatus('daily_rewards', false, T('status.daily_rewards.err') .. ': ' .. tostring(err), 'error')
    log('DAILY: err ' .. tostring(err))
  end
end


-- ===== ЗАЩИТА МАЛЫШКИ (timing reward) =====
TIMING_REWARD_AT = TIMING_REWARD_AT or 0
TIMING_REWARD_TRIES = TIMING_REWARD_TRIES or 0
TIMING_REWARD_FAIL_UNTIL = TIMING_REWARD_FAIL_UNTIL or 0
TIMING_REWARD_LAST_NEXT = TIMING_REWARD_LAST_NEXT or nil

function doTimingRewardTick(st)
  if not botFlagExists() then return end
  if not st or st.rewards ~= true or st.timing_reward ~= true then return end
  if not gameReady() then return end

  local pm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_PLAYER)
  if not pm then
    saveStatus('timing_reward', false, T('status.timing_reward.no_model'), 'error')
    return
  end

  local okN, nextTime = pcall(function() return pm:getTimingRewardNextTime() end)
  nextTime = okN and tonumber(nextTime) or 0
  local now = tonumber(xyd.getServerTime()) or Time.time
  local rest = nextTime - now

  if rest > 0 then
    saveStatus('timing_reward', true,
      T('status.timing_reward.wait', fmtTime(rest)), 'success')
    return
  end

  if Time.time < TIMING_REWARD_FAIL_UNTIL then
    saveStatus('timing_reward', false, T('status.timing_reward.stuck'), 'error')
    return
  end

  if Time.time - TIMING_REWARD_AT < 2.5 then return end

  if TIMING_REWARD_LAST_NEXT == nextTime and TIMING_REWARD_TRIES >= 2 then
    TIMING_REWARD_FAIL_UNTIL = Time.time + 300
    TIMING_REWARD_TRIES = 0
    saveStatus('timing_reward', false, T('status.timing_reward.stuck'), 'error')
    log('TIMING: не удалось забрать (next=' .. tostring(nextTime) .. ')')
    return
  end
  if TIMING_REWARD_LAST_NEXT ~= nextTime then
    TIMING_REWARD_LAST_NEXT = nextTime
    TIMING_REWARD_TRIES = 0
  end

  TIMING_REWARD_AT = Time.time
  TIMING_REWARD_TRIES = TIMING_REWARD_TRIES + 1
  local ok, err = pcall(function()
    local msg = messages_pb.get_timing_reward_req()
    xyd.Backend.get():request(xyd.mid.GET_TIMING_REWARD, msg)
  end)
  if ok then
    saveStatus('timing_reward', true, T('status.timing_reward.claim'), 'running')
    log('TIMING: claim next=' .. tostring(nextTime) .. ' now=' .. tostring(now))
  else
    saveStatus('timing_reward', false, T('status.timing_reward.err') .. ': ' .. tostring(err), 'error')
    log('TIMING: err ' .. tostring(err))
  end
end


-- ===== ТОРГОВЛЯ НА ЧЕРНОМ РЫНКЕ (wish_window / ModelType.WISH) =====
BLACK_MARKET_AT = BLACK_MARKET_AT or 0
BLACK_MARKET_INFO_AT = BLACK_MARKET_INFO_AT or 0
BLACK_MARKET_NAMES = { 'Карго', 'Наличные', 'Чеки', 'Амуниция', 'Металл' }

BLACK_MARKET_VISIT = BLACK_MARKET_VISIT or 0
BLACK_MARKET_VISIT_LIMIT = 30

function doBlackMarketTick(st)
  if not botFlagExists() then BLACK_MARKET_VISIT = 0; return end
  if not st or st.rewards ~= true or st.black_market ~= true then BLACK_MARKET_VISIT = 0; return end
  if not gameReady() then return end

  local mdl = xyd.ModelManager.get():loadModel(xyd.ModelType.WISH)
  if not mdl then
    saveStatus('black_market', false, T('status.black_market.no_model'), 'error')
    return
  end

  if not mdl.wishInfoLoaded_ then
    if Time.time - BLACK_MARKET_INFO_AT > 5 then
      BLACK_MARKET_INFO_AT = Time.time
      pcall(function()
        local msg = messages_pb.get_wish_info_req()
        xyd.Backend.get():request(xyd.mid.GET_WISH_INFO, msg)
      end)
    end
    saveStatus('black_market', true, T('status.black_market.loading'), 'running')
    return
  end

  local freeWish = tonumber(mdl.freeWish_) or 0
  local totalWish = tonumber(mdl.totalWish_) or 0
  local todayWish = tonumber(mdl.todayWish_) or 0

  if totalWish <= 0 then
    saveStatus('black_market', true, T('status.black_market.full', todayWish), 'success')
    return
  end
  if freeWish <= 0 then
    saveStatus('black_market', true, T('status.black_market.nothing', todayWish), 'success')
    return
  end

  if Time.time - BLACK_MARKET_AT < 2.5 then return end
  if BLACK_MARKET_VISIT >= BLACK_MARKET_VISIT_LIMIT then
    saveStatus('black_market', true, T('status.black_market.visit_limit', BLACK_MARKET_VISIT_LIMIT), 'success')
    return
  end

  local idx = tonumber(st.black_market_type) or 1
  if idx < 1 or idx > 5 then idx = 1 end
  local codes = {
    xyd.ResourceCode.WOOD, xyd.ResourceCode.FOOD, xyd.ResourceCode.STEEL,
    xyd.ResourceCode.IRON, xyd.ResourceCode.MITHRIL
  }

  local buildingID = 14
  pcall(function()
    local bm = xyd.ModelManager.get():loadModel(xyd.ModelType.BUILDING)
    local info = bm:getBuildingInfoByCategory(xyd.CityBuildingType.TREVI_FOUNTAIN)
    if info then buildingID = info:getID() end
  end)

  BLACK_MARKET_AT = Time.time
  local ok, err = pcall(function()
    local msg = messages_pb.wish_for_resource_req()
    msg.building_id = buildingID
    msg.resource_code = codes[idx]
    xyd.Backend.get():request(xyd.mid.WISH_FOR_RESOURCE, msg)
  end)
  if ok then
    BLACK_MARKET_VISIT = BLACK_MARKET_VISIT + 1
    saveStatus('black_market', true,
      T('status.black_market.claim', BLACK_MARKET_NAMES[idx], freeWish, todayWish), 'running')
    log('BM: wish type=' .. tostring(idx) .. ' code=' .. tostring(codes[idx])
        .. ' free=' .. freeWish .. ' total=' .. totalWish)
  else
    saveStatus('black_market', false, T('status.black_market.err') .. ': ' .. tostring(err), 'error')
    log('BM: err ' .. tostring(err))
  end
end


-- ===== ОТМЕТИТЬСЯ (ежедневные поставки, SIGN_DAILY) =====
SIGN_AT = SIGN_AT or 0
SIGN_REQ_AT = SIGN_REQ_AT or 0

function doSignTick(st)
  if not botFlagExists() then return end
  if not st or st.rewards ~= true or st.sign ~= true then return end
  if not gameReady() then return end

  local pm = playerModel()
  if not pm then
    saveStatus('sign', false, T('status.sign.no_model'), 'error')
    return
  end

  local info = nil
  pcall(function() info = pm:getDailySignedInfo() end)
  if not info then
    saveStatus('sign', false, T('status.sign.no_model'), 'error')
    return
  end

  local tableID = nil
  pcall(function() tableID = info:getTableID() end)
  if not tableID or tableID == 0 then
    if Time.time - SIGN_REQ_AT > 5 then
      SIGN_REQ_AT = Time.time
      pcall(function()
        local msg = messages_pb.get_daily_signed_info_req()
        xyd.Backend.get():request(xyd.mid.GET_DAILY_SIGNED_INFO, msg)
      end)
    end
    saveStatus('sign', true, T('status.sign.loading'), 'running')
    return
  end

  local lastTime = nil
  pcall(function() lastTime = info:getLastTime() end)
  local day = 0
  pcall(function() day = xyd.tables.newSigned:getDay(tableID) or 0 end)

  if lastTime and lastTime >= 0 then
    saveStatus('sign', true, T('status.sign.already', day), 'success')
    return
  end

  if Time.time - SIGN_AT < 2.5 then return end

  local giftID = nil
  pcall(function()
    local gifts = xyd.tables.newSigned:getGiftIDs(tableID)
    if gifts and #gifts > 0 then giftID = gifts[1] end
  end)

  SIGN_AT = Time.time
  local ok, err = pcall(function()
    local msg = messages_pb.sign_daily_req()
    if giftID then msg.gift_id = giftID end
    xyd.Backend.get():request(xyd.mid.SIGN_DAILY, msg)
  end)
  if ok then
    saveStatus('sign', true, T('status.sign.claim', day), 'running')
    log('SIGN: request day=' .. tostring(day) .. ' gift=' .. tostring(giftID))
  else
    saveStatus('sign', false, T('status.sign.err') .. ': ' .. tostring(err), 'error')
    log('SIGN: err ' .. tostring(err))
  end
end


-- ===== ТЮРЬМА (underground_prison, «Beauty PVE») =====
PRISON_AT = PRISON_AT or 0
PRISON_ASSIGN_AT = PRISON_ASSIGN_AT or 0
PRISON_FORM_SENT = PRISON_FORM_SENT or nil
PRISON_SWEEP_TRY = PRISON_SWEEP_TRY or false
PRISON_BATTLE_AT = PRISON_BATTLE_AT or 0
PRISON_BATTLE_TRIES = PRISON_BATTLE_TRIES or 0
PRISON_CFG = PRISON_CFG or nil
PRISON_LAST_LOG = PRISON_LAST_LOG or ''

local function prisonModelInstance()
  local ok, m = pcall(function()
    return xyd.ModelManager.get():loadModel(xyd.ModelType.UNDERGROUND_PRISON)
  end)
  if ok and m then return m end
  return nil
end

-- герои «как в игре» (как их подбирает окно марша по умолчанию)
local function prisonDefaultHeroes()
  local ids = {}
  pcall(function()
    local hm = xyd.ModelManager.get():loadModel(xyd.ModelType.HERO)
    local maxNum = nil
    pcall(function() maxNum = tonumber(xyd.getHeroMaxMarchNum()) or nil end)
    if not maxNum or maxNum <= 0 then maxNum = 5 end
    local free = hm:getFreeHeros({}) or {}
    for _, hid in ipairs(free) do
      local canGo = true
      pcall(function() canGo = hm:canHeroMarchOutByEnergy(hid) ~= false end)
      local heli = false
      pcall(function() heli = xyd.checkIfHelicopter(hid) == true end)
      if canGo and not heli then
        ids[#ids + 1] = hid
        if #ids >= maxNum then break end
      end
    end
  end)
  return ids or {}
end

-- назначает войска тюрьмы: формирование 1..6 или «как в игре» (0)
local function prisonSendAssign(form)
  local army = {}
  if form and form > 0 then
    pcall(function() army = buildFormationArmy(form) or {} end)
  else
    pcall(function() army = buildDefaultArmy() or {} end)
  end
  if #army == 0 then return false, 'no_troops' end
  local msg = messages_pb.set_beauty_pve_battle_info_req()
  for _, it in ipairs(army) do
    local a = messages_pb.army_list_info()
    a.army_id = it.id
    a.army_num = it.num
    table.insert(msg.army_list, a)
  end
  if form and form > 0 then
    pcall(function()
      local fm = xyd.ModelManager.get():loadModel(xyd.ModelType.FORMATION)
      local info = fm and fm:getInfoByID(form) or nil
      if not info then return end
      local hids = {}
      pcall(function() hids = info:getHeroIDs() or {} end)
      local hmodel = nil
      pcall(function() hmodel = xyd.ModelManager.get():loadModel(xyd.ModelType.HERO) end)
      for _, hid in ipairs(hids) do
        local skip = false
        pcall(function() skip = xyd.checkIfHelicopter(hid) == true end)
        if not skip then
          local canGo = true
          if hmodel then
            pcall(function() canGo = hmodel:canHeroMarchOutByEnergy(hid) ~= false end)
          end
          if canGo then table.insert(msg.hero_list, hid) end
        end
      end
    end)
  else
    local hids = prisonDefaultHeroes()
    for _, hid in ipairs(hids) do
      table.insert(msg.hero_list, hid)
    end
  end
  if #msg.hero_list == 0 then return false, 'no_heroes' end
  xyd.Backend.get():request(xyd.mid.SET_BEAUTY_PVE_BATTLE_INFO, msg)
  return true, #army, #msg.hero_list
end

function doPrisonTick(st)
  if not botFlagExists() then return end
  if not st or st.prison ~= true then
    PRISON_CFG = nil
    PRISON_FORM_SENT = nil
    PRISON_SWEEP_TRY = false
    PRISON_AT = 0
    PRISON_BATTLE_AT = 0
    PRISON_BATTLE_TRIES = 0
    PRISON_LAST_LOG = ''
    PRISON_INFO_TRIES = 0
    PRISON_PREFETCH_AT = nil
    return
  end
  if not gameReady() then return end

  local diff = tonumber(st.prison_difficulty) or 1
  if diff < 1 or diff > 3 then diff = 1 end
  local form = tonumber(st.prison_formation) or 0
  local sweepWanted = st.prison_sweep == true
  local formName = (form > 0) and tostring(form) or T('status.prison.form_auto')
  local cfg = tostring(diff) .. '|' .. tostring(form) .. '|' .. tostring(sweepWanted)
  if PRISON_CFG ~= cfg then
    PRISON_CFG = cfg
    PRISON_FORM_SENT = nil
    PRISON_SWEEP_TRY = false
    PRISON_AT = 0
    PRISON_BATTLE_AT = 0
    PRISON_BATTLE_TRIES = 0
    PRISON_LAST_LOG = ''
    PRISON_INFO_TRIES = 0
    PRISON_PREFETCH_AT = nil
  end

  local m = prisonModelInstance()
  if not m then
    saveStatus('prison', false, T('status.prison.no_model'), 'error')
    return
  end

  -- После рестарта игры модель тюрьмы пустая. Сначала запрашиваем данные,
  -- иначе isSelectedMarch() ещё nil и SET_BEAUTY_PVE_BATTLE_INFO получает 1101.
  local preLayer, preStep = nil, nil
  pcall(function() preLayer = m:getCurrLayer() end)
  pcall(function() preStep = m:getCurrStep() end)
  if not preLayer or not preStep then
    if not PRISON_PREFETCH_AT then
      PRISON_PREFETCH_AT = Time.time
      pcall(function() m:requestGameInfo() end)
      saveStatus('prison', true, T('status.prison.loading'), 'running')
      return
    elseif Time.time - PRISON_PREFETCH_AT < 5 then
      saveStatus('prison', true, T('status.prison.loading'), 'running')
      return
    end
  end


  -- 1) назначение войск: один раз за конфиг (формирование 1..6; либо «как в игре»,
  --    если войска не назначены). Отказ сервера (лимит дня) — не ошибка.
  local assigned = false
  pcall(function()
    local v = m:isSelectedMarch()
    local n = tonumber(v)
    assigned = (v == true) or (n ~= nil and n ~= 0)
  end)
  local needAssign = false
  if form > 0 then
    needAssign = (PRISON_FORM_SENT ~= form) or (not assigned)
  else
    needAssign = not assigned
  end
  if needAssign then
    if Time.time - (PRISON_ASSIGN_AT or 0) > 3 then
      PRISON_ASSIGN_AT = Time.time
      local okA, okRes, errRes = pcall(prisonSendAssign, form)
      if okA and okRes == false and errRes == 'no_troops' then
        saveStatus('prison', false, T('status.prison.no_troops', formName), 'error')
        return
      end
      if okA and okRes == false and errRes == 'no_heroes' then
        log('PRISON: no free heroes for assignment')
        saveStatus('prison', true, T('status.prison.no_heroes'), 'success')
        return
      end
      if not okA then log('PRISON: assign err ' .. tostring(okRes)) end
      PRISON_FORM_SENT = form
      log('PRISON: assign form=' .. tostring(form) .. ' ok=' .. tostring(okA))
      saveStatus('prison', true, T('status.prison.assign', formName), 'running')
    end
    return
  end

  -- 2) данные тюрьмы; если их нет (аккаунт ещё не начинал) — как игра:
  --    окно боя вызывает START_BEAUTY_PVE_NEW_LAYER
  local layer = nil
  pcall(function() layer = m:getCurrLayer() end)
  local stepNow = nil
  pcall(function() stepNow = m:getCurrStep() end)
  if not layer or not stepNow then
    if Time.time - (PRISON_AT or 0) > 5 then
      PRISON_AT = Time.time
      PRISON_INFO_TRIES = (PRISON_INFO_TRIES or 0) + 1
      if PRISON_INFO_TRIES >= 3 then
        PRISON_INFO_TRIES = 0
        log('PRISON: нет данных — начинаю новый слой')
        pcall(function() m:requestStartNewLayer() end)
        saveStatus('prison', true, T('status.prison.start_layer'), 'running')
        return
      end
      pcall(function() m:requestGameInfo() end)
    end
    saveStatus('prison', true, T('status.prison.loading'), 'running')
    return
  end
  PRISON_INFO_TRIES = 0

  -- 2) зачистка — один раз при старте функции
  if sweepWanted and not PRISON_SWEEP_TRY then
    PRISON_SWEEP_TRY = true
    local stS, target, stamina = nil, nil, nil
    pcall(function() stS, target, stamina = m:getSweepPreview() end)
    if stS == 1 then
      PRISON_AT = Time.time
      local okS, errS = pcall(function()
        local _, tgt = m:getSweepState()
        m:requestSweepLayer(tgt)
      end)
      if okS then
        saveStatus('prison', true, T('status.prison.sweep', tostring(target or 0), tostring(stamina or 0)), 'running')
      else
        saveStatus('prison', false, T('status.prison.err') .. ': ' .. tostring(errS), 'error')
      end
      return
    else
      log('PRISON: sweep unavailable status=' .. tostring(stS))
      saveStatus('prison', true, T('status.prison.sweep_na'), 'running')
    end
  end

  -- 3) долг по баффам зачистки — отклоняем (баффы не берём)
  local sb = nil
  pcall(function() sb = m:getSweepBuffs() end)
  if sb and #sb > 0 then
    if Time.time - (PRISON_AT or 0) > 2 then
      PRISON_AT = Time.time
      pcall(function() m:requestAbortAllSweepBuffs() end)
    end
    saveStatus('prison', true, T('status.prison.buff_skip'), 'running')
    return
  end

  -- 4) бои
  local step = nil
  pcall(function() step = m:getCurrStep() end)
  local allClear = false
  pcall(function() allClear = m:isAllClear() == true end)
  local dbg = tostring(layer) .. '/' .. tostring(step) .. '/' .. tostring(assigned) .. '/' .. tostring(allClear) .. '/' .. diff
  if dbg ~= PRISON_LAST_LOG then
    PRISON_LAST_LOG = dbg
    log('PRISON: layer=' .. tostring(layer) .. ' step=' .. tostring(step)
        .. ' march=' .. tostring(assigned) .. ' clear=' .. tostring(allClear) .. ' diff=' .. diff)
  end
  if allClear then
    saveStatus('prison', true, T('status.prison.all_clear', tostring(layer or 0)), 'success')
    return
  end

  if step == 3 then   -- LOSE_CONTINUE: поражение — стоп
    saveStatus('prison', true, T('status.prison.lost', tostring(layer or 0)), 'success')
    return
  end

  if step ~= 0 then PRISON_BATTLE_TRIES = 0 end

  if step == 0 and PRISON_BATTLE_AT > 0 and (Time.time - PRISON_BATTLE_AT) < 15 then
    return
  end

  if Time.time - (PRISON_AT or 0) < 3 then return end
  PRISON_AT = Time.time

  if step == 1 then   -- CHOOSING_BUFF: баффы не берём — пропуск
    local okB, errB = pcall(function() m:requestChooseBuff(-1, nil) end)
    if okB then
      saveStatus('prison', true, T('status.prison.buff_skip'), 'running')
    else
      saveStatus('prison', false, T('status.prison.err') .. ': ' .. tostring(errB), 'error')
    end
    return
  end

  if step == 2 or step == 4 then   -- LAYER_FINISH / CHOOSE_BUFF_FINISH
    local okN, errN = pcall(function() m:requestStartNewLayer() end)
    if okN then
      saveStatus('prison', true, T('status.prison.next_layer', tostring(layer or 0)), 'running')
    else
      saveStatus('prison', false, T('status.prison.err') .. ': ' .. tostring(errN), 'error')
    end
    return
  end

  -- бой (LAYER_START); войска могут быть уже назначены ранее — просто пробуем
  if PRISON_BATTLE_TRIES >= 5 then
    saveStatus('prison', false, T('status.prison.battle_fail'), 'error')
    return
  end
  PRISON_BATTLE_TRIES = PRISON_BATTLE_TRIES + 1
  PRISON_BATTLE_AT = Time.time
  local okF, errF = pcall(function() m:requestBattle(diff) end)
  if okF then
    saveStatus('prison', true, T('status.prison.fight', T('status.prison.diff' .. tostring(diff)), tostring(layer or 0)), 'running')
    log('PRISON: battle layer=' .. tostring(layer) .. ' diff=' .. tostring(diff) .. ' try=' .. tostring(PRISON_BATTLE_TRIES))
  else
    saveStatus('prison', false, T('status.prison.err') .. ': ' .. tostring(errF), 'error')
  end
end

-- итоговый статус «Плантации» (и для обычного пути, и для блока кражи)
function gardenFinish(nowSrv)
  nowSrv = nowSrv or Time.time
  local parts = { gardenStatusText(GARDEN_STATS) }
  if GARDEN_STEAL_LIMIT then
    table.insert(parts, T('status.plantation.steal_limit_line', GARDEN_STOLEN))
  end
  local ph = 'success'
  if GARDEN_STATS.err then
    ph = 'error'
    if GARDEN_LAST_ERR then table.insert(parts, GARDEN_LAST_ERR) end
  end
  gardenSaveStatus( ph == 'error', table.concat(parts, '\n'), ph)
end

function doPlantationTick(st)
  if not botFlagExists() then
    GARDEN_STATS.harv = {}; GARDEN_STATS.plant = {}; GARDEN_STATS.sell = {}; GARDEN_STATS.buy = {}
    GARDEN_STATS.err = false
    GARDEN_STATUS_AT = 0; GARDEN_STATUS_TEXT = ''; GARDEN_STATUS_STATE = ''
    GARDEN_CHILD_STATUS = {}
    return
  end
  if not st or st.plantation ~= true then
    GARDEN_DENIED = {}
    GARDEN_DONE = {}
    GARDEN_STATS.harv = {}; GARDEN_STATS.plant = {}; GARDEN_STATS.sell = {}; GARDEN_STATS.buy = {}
    GARDEN_STATS.err = false
    GARDEN_STATUS_AT = 0; GARDEN_STATUS_TEXT = ''; GARDEN_STATUS_STATE = ''
    GARDEN_CHILD_STATUS = {}
    return
  end
  -- готовность: как у остальных функций (после загрузки базы)
  if not gameReady() then return end

  local nowSrv = Time.time
  pcall(function() nowSrv = tonumber(xyd.getServerTime()) or Time.time end)
  GARDEN_STATS.err = false   -- ошибки считаем заново каждый тик
  GARDEN_LAST_ERR = nil

  -- 1) бесплатные семена
  if GARDEN_FREE == true then
    pcall(function()
      local msg = messages_pb.get_free_seed_req()
      xyd.Backend.get():request(xyd.mid.GET_FREE_SEED, msg)
    end)
    GARDEN_FREE = false
    gardenSaveStatus( true, T('status.plantation.free'), 'running')
    return
  end

  -- 2) данные сада
  if #GARDEN_LIST == 0 and not GARDEN_INFO_GOT then
    if GARDEN_INFO_TRIES >= 10 then
      gardenSaveStatus( false, T('status.plantation.err_info'), 'error')
      return
    end
    gardenRequestInfo()
    gardenSaveStatus( true, T('status.plantation.loading'), 'running')
    return
  end

  -- 3) сбор (без ожидания созревания)
  local harvested = 0
  for _, it in ipairs(GARDEN_LIST) do
    local et = tonumber(it.end_time) or 0
    local left = et - nowSrv
    -- end_time=0: обычно пусто, но если участок в list — проверим сбором
    if et == 0 and it.checked ~= true then
      it.checked = true
      pcall(function()
        local msg = messages_pb.get_plant_result_req()
        msg.district_id = it.district_id
        xyd.Backend.get():request(xyd.mid.GET_PLANT_RESULT, msg)
      end)
    elseif et > 0 then
      if left <= 0 then
        pcall(function()
          local msg = messages_pb.get_plant_result_req()
          msg.district_id = it.district_id
          xyd.Backend.get():request(xyd.mid.GET_PLANT_RESULT, msg)
        end)
        local fl = GARDEN_SEED_FLOWER[it.seed_id] or it.seed_id
        local nm = itemName(fl)
        local dupH = false
        for _, x in ipairs(GARDEN_STATS.harv) do
          if x == nm then dupH = true; break end
        end
        if not dupH then table.insert(GARDEN_STATS.harv, nm) end
        it.end_time = 0
        harvested = harvested + 1
      end
    end
  end
  if harvested > 0 then
    GARDEN_SELL_DONE = false   -- собрали новое: можно продавать
    gardenSaveStatus( true, gardenStatusText(GARDEN_STATS), 'running')
    gardenRequestInfo()
  end
  -- 4) посадка (сначала счастливое, потом остальные)
  local occupied = {}
  for _, it in ipairs(GARDEN_LIST) do
    if (tonumber(it.end_time) or 0) > nowSrv then
      occupied[it.district_id] = true
    end
  end
  local empty = {}
  for _, did in ipairs(GARDEN_ALL) do
    if not occupied[did] then table.insert(empty, { district_id = did }) end
  end
  if #empty > 0 then
    local planted = 0
    for i, it in ipairs(empty) do
      local sid = nil
      if GARDEN_LUCKY and i == 1 then
        sid = GARDEN_LUCKY
      else
        sid = GARDEN_SEED_IDS[math.min(i, #GARDEN_SEED_IDS)]
      end
      if sid then
        local ok = pcall(function()
          local msg = messages_pb.plant_on_district_req()
          msg.district_id = it.district_id
          msg.seed_id = sid
          xyd.Backend.get():request(xyd.mid.PLANT_ON_DISTRICT, msg)
        end)
        if ok then
          planted = planted + 1
          it.end_time = nowSrv + 60   -- локально: занят
          table.insert(GARDEN_LIST, { district_id = it.district_id, end_time = nowSrv + 60 })
        end
      end
    end
    if planted > 0 then
      local pcount, porder = {}, {}
      for i, it in ipairs(empty) do
        local sid = nil
        if GARDEN_LUCKY and i == 1 then sid = GARDEN_LUCKY
        else sid = GARDEN_SEED_IDS[math.min(i, #GARDEN_SEED_IDS)] end
        local nm = itemName(sid)
        if not pcount[nm] then pcount[nm] = 0; table.insert(porder, nm) end
        pcount[nm] = pcount[nm] + 1
      end
      for _, nm in ipairs(porder) do
        table.insert(GARDEN_STATS.plant, nm .. ' х ' .. tostring(pcount[nm]))
      end
      gardenSaveStatus( true, gardenStatusText(GARDEN_STATS), 'running')
      gardenRequestInfo()
    else
      GARDEN_STATS.err = true
      GARDEN_LAST_ERR = T('status.plantation.err_seeds')
      gardenSaveStatus( false, GARDEN_LAST_ERR, 'error')
      return   -- ошибка: не перезаписываем финалом
    end
  end

  -- 5.5) продажа цветов (кроме нужных для бафов)
  -- если ответа нет > 3 с — считаем продажу успешной
  if GARDEN_SELL_PENDING and (Time.time - GARDEN_SELL_LAST) > 3 then
    GARDEN_SELL_PENDING = nil
  end
  if st.plantation_sell == true and not GARDEN_SELL_DONE and not GARDEN_SELL_PENDING
     and Time.time - GARDEN_SELL_LAST > 1.5 then
    -- продаём ПО ОДНОМУ цветку за тик: ждём ответ сервера, отбитые → DENIED
    local next_id = nil
    for _, item_id in ipairs(GARDEN_SELL) do
      if not GARDEN_KEEP[item_id] and not GARDEN_SELL_DENIED[item_id] then
        next_id = item_id
        break
      end
    end
    if next_id then
      local ok = pcall(function()
        local msg = messages_pb.use_resource_item_req()
        msg.item_id = next_id
        msg.item_num = 999
        xyd.Backend.get():request(xyd.mid.USE_RESOURCE_ITEM, msg)
      end)
      if ok then
        GARDEN_SELL_PENDING = next_id
        GARDEN_SELL_LAST = Time.time
        gardenChildStatus('plantation_sell', true, T('status.plantation.sell_wait'), 'running')
        return
      end
    else
      -- все обработаны
      GARDEN_SELL_DONE = true
      local real = {}
      for _, iid in ipairs(GARDEN_SELL) do
        if not GARDEN_KEEP[iid] and not GARDEN_SELL_DENIED[iid] then
          table.insert(real, itemName(iid))
        end
      end
      GARDEN_STATS.sell = real
      if #real > 0 then
        gardenChildStatus('plantation_sell', true, gardenStatusText(GARDEN_STATS), 'running')
      end
    end
  end

  -- 6) покупки в магазине
  local chosen = st.plantation_buy or {}
  if #chosen > 0 and Time.time - GARDEN_LAST_AT > 1.0 then
    local bought, spent, noMoney = 0, 0, false
    for _, shop_id in ipairs(chosen) do
      if not GARDEN_DENIED[shop_id] and not GARDEN_DONE[shop_id] then
        local limit = gardenLimit(shop_id)
        local have = tonumber(GARDEN_BUY_TIMES[shop_id]) or 0
        -- если лимит неизвестен (0) — пробуем купить пачку (решает сервер)
        local left = math.max(0, limit - have)
        if limit == 0 then left = GARDEN_BUY_NUM end
        if left <= 0 then
          GARDEN_DONE[shop_id] = true
        else
          local price = gardenPrice(shop_id)
          -- покупаем максимум: весь остаток лимита, сколько хватает очков
          local num = left
          if price > 0 and num * price > (GARDEN_SCORE or 0) then
            num = math.floor((GARDEN_SCORE or 0) / price)
          end
          if num <= 0 then
            GARDEN_DONE[shop_id] = true
            noMoney = true
          else
            local ok = pcall(function()
              local msg = messages_pb.buy_from_garden_shop_req()
              msg.shop_id = shop_id
              msg.num = num
              xyd.Backend.get():request(xyd.mid.BUY_FROM_GARDEN_SHOP, msg)
            end)
            if ok then
              GARDEN_BUY_PENDING = shop_id
              _GARDEN_LAST_SHOP = shop_id
              GARDEN_BUY_TIMES[shop_id] = have + num
              GARDEN_SCORE = math.max(0, (GARDEN_SCORE or 0) - num * price)   -- списываем очки
              bought = bought + num
              spent = spent + num * price
              GARDEN_LAST_AT = Time.time
              break
            end
          end
        end
      end
    end
    if bought > 0 then
      local bn = shopName(_GARDEN_LAST_SHOP or 0)
      local dupB = false
      for _, x in ipairs(GARDEN_STATS.buy) do
        if x == bn then dupB = true; break end
      end
      if not dupB and bn ~= '' then table.insert(GARDEN_STATS.buy, bn) end
      gardenSaveStatus( true, gardenStatusText(GARDEN_STATS), 'running')
    elseif noMoney then
      GARDEN_STATS.err = true
      GARDEN_LAST_ERR = T('status.plantation.no_money')
      gardenSaveStatus( false, GARDEN_LAST_ERR, 'error')
    end
  end

  -- 5.4) кража цветов у других игроков
  if st.plantation_steal == true then
    if (GARDEN_STOLEN or 0) >= 10 then
      GARDEN_STEAL_LIMIT = true
    end
    if not GARDEN_STEAL_LIMIT then
    local mm = xyd.ModelManager.get()
    local am = mm:loadModel(xyd.ModelType.ALLIANCE_PLANTATION)
    if not am then
      gardenChildStatus('plantation_steal', false, T('status.plantation.steal_err'), 'error')
      gardenFinish(nowSrv); return
    end

    -- ждём ответ о саде игрока
    if GARDEN_STEAL_MEMBER and (Time.time - GARDEN_STEAL_AT) > 2 then
      local did, sid = nil, nil
      pcall(function()
        local cur = nil
        pcall(function() cur = tonumber(am:getMemberID()) end)
        if cur and cur ~= GARDEN_STEAL_MEMBER then return end
        for _, v in pairs(am.memberDistrictList_ or {}) do
          local d = tonumber(v.district_id)
          local sd = tonumber(v.seed_id) or 0
          if d and sd > 0 then
            local k = tostring(GARDEN_STEAL_MEMBER) .. ':' .. tostring(d)
            if not GARDEN_STEAL_DONE[k] then did, sid = d, sd break end
          end
        end
      end)
      if did then
        local ok = pcall(function()
          local msg = messages_pb.steal_member_garden_flower_req()
          msg.member_id = GARDEN_STEAL_MEMBER
          msg.district_id = did
          xyd.Backend.get():request(xyd.mid.STEAL_MEMBER_GARDEN_FLOWER, msg)
        end)
        GARDEN_STEAL_DONE[tostring(GARDEN_STEAL_MEMBER) .. ':' .. tostring(did)] = true
        if ok then
          GARDEN_STOLEN = (GARDEN_STOLEN or 0) + 1
          local fl = GARDEN_SEED_FLOWER[sid] or sid
          local nm = itemName(fl)
          local dup = false
          for _, x in ipairs(GARDEN_STEAL_STATS) do
            if x == nm then dup = true break end
          end
          if not dup then table.insert(GARDEN_STEAL_STATS, nm) end
          gardenChildStatus('plantation_steal', true,
            T('status.plantation.steal_progress', table.concat(GARDEN_STEAL_STATS, ', '), GARDEN_STOLEN), 'running')
        else
          gardenChildStatus('plantation_steal', false, T('status.plantation.steal_err'), 'error')
        end
        GARDEN_STEAL_MEMBER = nil
      else
        -- у игрока нечего брать — идём к следующему
        GARDEN_STEAL_MEMBER = nil
      end
      gardenFinish(nowSrv); return
    end

    -- выбираем следующего игрока
    local pid = nil
    pcall(function()
      for _, v in pairs(am:getGardenList()) do
        local mid = tonumber(v.player_id)
        local cs = tonumber(v.can_steal_num) or 0
        if mid and cs > 0 and not GARDEN_STEAL_DONE[tostring(mid)] then
          pid = mid break
        end
      end
    end)

    if not pid then
      -- список пуст или все обработаны: запрашиваем (не чаще раза в 3 с)
      if #GARDEN_STEAL_STATS == 0 then
        if Time.time - (GARDEN_STEAL_LIST_AT or 0) > 3 then
          GARDEN_STEAL_LIST_AT = Time.time
          pcall(function() am:requestAllianceGardenInfo() end)
          gardenChildStatus('plantation_steal', true, T('status.plantation.steal_list'), 'running')
          gardenFinish(nowSrv); return
        end
        gardenChildStatus('plantation_steal', true, T('status.plantation.steal_nothing'), 'success')
      else
        local names = table.concat(GARDEN_STEAL_STATS, ', ')
        gardenChildStatus('plantation_steal', true,
          T('status.plantation.steal_done', names, GARDEN_STOLEN), 'success')
        GARDEN_STEAL_STATS = {}
      end
      gardenFinish(nowSrv); return
    end

    -- запрашиваем сад игрока
    local okr = pcall(function()
      local msg = messages_pb.get_member_garden_info_req()
      msg.member_id = pid
      xyd.Backend.get():request(xyd.mid.GET_MEMBER_GARDEN_INFO, msg)
    end)
    if okr then
      GARDEN_STEAL_MEMBER = pid
      GARDEN_STEAL_AT = Time.time
      gardenChildStatus('plantation_steal', true, T('status.plantation.steal_look'), 'running')
    else
      GARDEN_STEAL_DONE[tostring(pid)] = true
    end
    gardenFinish(nowSrv); return
    end
  end

  gardenFinish(nowSrv)
end




-- ===== БОНУС БАЗЫ: щит и бонус к скорости грабежа =====
-- (глобальные, чтобы не упираться в лимит 200 локалов LuaJIT)
CITYBUFF = CITYBUFF or {}
CITYBUFF.SHIELD_TYPE = 50000    -- xyd.CityBuffType.WAR_PROTECTION
CITYBUFF.ROBBERY_TYPE = 50006   -- xyd.CityBuffType.GATHER_SPEED_UP
CITYBUFF.SHIELD_ITEMS = { 21030002, 21030003, 21030004, 21030005, 21056210, 21056211 }
CITYBUFF.ROBBERY_ITEMS = { 21030018, 21030019 }
CITYBUFF.MARGIN = 180           -- обновлять щит, когда до конца <= 3 минут
CITYBUFF.pending = CITYBUFF.pending or nil
CITYBUFF.buy = CITYBUFF.buy or nil
CITYBUFF.errAt = CITYBUFF.errAt or 0

function cityBuffRemain(buffType)
  local r = 0
  pcall(function()
    local bi = playerModel():getBuffInfo()
    local now = tonumber(xyd.getServerTime()) or 0
    local e = tonumber(bi:getCityBuffEndTimeByType(buffType)) or 0
    if e > now then r = e - now end
  end)
  return math.floor(r)
end

function cityBuffItemNum(itemID)
  local n = 0
  pcall(function()
    local bp = playerModel():getBackpack()
    n = tonumber(bp:getItemNum(itemID)) or 0
  end)
  return n
end

function cityBuffItemDuration(itemID)
  local t = 0
  pcall(function()
    local bid = xyd.tables.item:getPara2(itemID)
    if bid then
      t = tonumber(xyd.tables.citybuff:getTime(bid)) or 0
    end
  end)
  return t
end

function cityBuffUse(itemID)
  local ok, err = pcall(function()
    local msg = messages_pb.use_backpack_items_req()
    local it = messages_pb.use_items_info()
    it.item_id = itemID
    it.item_num = 1
    table.insert(msg.item_list, it)
    xyd.Backend.get():request(xyd.mid.USE_BACKPACK_ITEMS, msg)
  end)
  if not ok then log('CITYBUFF: use err ' .. tostring(err)) end
  return ok
end

function cityBuffBuyItem(itemID)
  local ok, err = pcall(function()
    local msg = messages_pb.buy_item_req()
    msg.item_id = itemID
    msg.item_num = 1
    xyd.Backend.get():request(xyd.mid.BUY_ITEM, msg)
  end)
  if not ok then log('CITYBUFF: buy err ' .. tostring(err)) end
  return ok
end

-- самый «долгий» предмет из списка (среди имеющихся или для покупки)
function cityBuffPick(items, onlyAvailable)
  local best, bestT = nil, -1
  for _, id in ipairs(items) do
    if (not onlyAvailable) or cityBuffItemNum(id) > 0 then
      local t = cityBuffItemDuration(id)
      if t > bestT then best, bestT = id, t end
    end
  end
  if onlyAvailable and best == nil then return nil end
  if best == nil then return items[1] end
  return best
end

function doCityBuffTick(st)
  local cb = CITYBUFF
  cb.st = cb.st or {}
  if not botFlagExists() then cb.st = {}; cb.noGold = nil; return end
  if not st or st.city_buff ~= true then cb.st = {}; cb.noGold = nil; return end
  if not gameReady() then return end

  local sRemain = cityBuffRemain(cb.SHIELD_TYPE)
  local rRemain = cityBuffRemain(cb.ROBBERY_TYPE)

  local function tickOne(key, kind, on, items, remain, margin)
    local pfx = 'status.city_buff.' .. ((kind == 'shield') and 'shield.' or 'robbery.')
    local s = cb.st[kind] or {}
    cb.st[kind] = s
    if not on then return end

    local extra = {}
    if kind == 'shield' then extra.shield_remain = remain
    else extra.robbery_remain = remain end

    -- покупка за золото: ждём появления предмета в рюкзаке
    if s.buy then
      if Time.time - s.buyAt > 20 then
        s.buy = nil
        s.errAt = Time.time
        if cb.noGold then
          log('CITYBUFF: ' .. kind .. ' — недостаточно золота')
          saveStatus(key, false, T(pfx .. 'no_gold'), 'error', { no_gold = 1 })
        else
          log('CITYBUFF: ' .. kind .. ' — покупка не подтвердилась')
          saveStatus(key, false, T(pfx .. 'buy_fail'), 'error')
        end
        return
      end
      if cityBuffItemNum(s.buy) > 0 then
        if cityBuffUse(s.buy) then
          s.pending = true; s.pendingAt = Time.time
        end
        s.buy = nil
      end
      saveStatus(key, true, T(pfx .. 'buying'), 'running')
      return
    end

    -- ждём подтверждения активации
    if s.pending then
      local okNow
      if margin > 0 then okNow = remain > margin else okNow = remain > 0 end
      if okNow then
        log('CITYBUFF: ' .. kind .. ' активирован (осталось ' .. tostring(remain) .. ')')
        s.pending = nil
        cb.noGold = nil
      elseif Time.time - s.pendingAt > 20 then
        s.pending = nil
        s.errAt = Time.time
        log('CITYBUFF: ' .. kind .. ' не подтвердился')
        saveStatus(key, false, T(pfx .. 'err'), 'error')
        return
      else
        saveStatus(key, true, T(pfx .. 'activating'), 'running')
        return
      end
    end

    -- нужно активировать?
    local need
    if margin > 0 then need = remain <= margin else need = remain <= 0 end
    if not need then
      if remain > 0 then
        saveStatus(key, true, T(pfx .. 'active', fmtDur(remain)), 'success', extra)
      else
        saveStatus(key, true, T(pfx .. 'none'), 'success', extra)
      end
      return
    end

    -- берём предмет из рюкзака
    local item = cityBuffPick(items, true)
    if item then
      if cityBuffUse(item) then
        s.pending = true; s.pendingAt = Time.time
        log('CITYBUFF: ' .. kind .. ' use item=' .. tostring(item) .. ' remain=' .. tostring(remain))
        saveStatus(key, true, T(pfx .. 'activating'), 'running')
      else
        saveStatus(key, false, T(pfx .. 'err'), 'error')
      end
      return
    end

    -- предметов нет
    if kind ~= 'shield' then
      saveStatus(key, false, T(pfx .. 'no_item'), 'error')
      return
    end
    if cb.noGold then
      -- уже знаем, что золота нет — не долбим покупкой
      saveStatus(key, false, T(pfx .. 'no_gold'), 'error', { no_gold = 1 })
      return
    end
    if Time.time - (s.errAt or 0) < 60 then
      saveStatus(key, false, T(pfx .. 'no_item'), 'error')
      return
    end
    local buyItem = cityBuffPick(items, false)
    if cityBuffBuyItem(buyItem) then
      s.buy = buyItem; s.buyAt = Time.time
      log('CITYBUFF: ' .. kind .. ' buy item=' .. tostring(buyItem))
      saveStatus(key, true, T(pfx .. 'buying'), 'running')
    else
      saveStatus(key, false, T(pfx .. 'err'), 'error')
    end
  end

  tickOne('city_buff_shield', 'shield', st.city_buff_shield == true,
          cb.SHIELD_ITEMS, sRemain, cb.MARGIN)
  tickOne('city_buff_robbery', 'robbery', st.city_buff_robbery == true,
          cb.ROBBERY_ITEMS, rRemain, 0)
end



-- ===== ПРОИЗВОДСТВО САМОЦВЕТОВ (Ломбард / Workshop) =====
-- настройки: gems_name = 'random' или para1 названия (1..12); gems_color = grey|green|blue
GEMS = GEMS or {}
GEMS.name = GEMS.name or 'random'
GEMS.grade = GEMS.grade or 'grey'
GEMS.pendingAt = GEMS.pendingAt or 0
GEMS.loadAt = GEMS.loadAt or 0
GEMS.lastCnt = GEMS.lastCnt or -1
GEMS.tries = GEMS.tries or 0

function gemsModel()
  local m = nil
  pcall(function() m = xyd.ModelManager.get():loadModel(xyd.ModelType.WORKSHOP) end)
  return m
end

function gemsGradeColor(grade)
  if grade == 'green' then return 1 end
  if grade == 'blue' then return 2 end
  return 0   -- 'grey' (серые)
end

-- выбираем предмет: грейд = цвет (0 серый / 1 зелёный / 2 синий),
-- имя = para1 (1..12) либо 'random'
function gemsPickItem(name, grade)
  local wantColor = gemsGradeColor(grade)
  local ids = {}
  local ok = pcall(function()
    local all = xyd.tables.item:getItemsByTypes(xyd.ItemType.MATERIAL) or {}
    for _, id in ipairs(all) do
      local c, p1 = -1, 0
      pcall(function() c = tonumber(xyd.tables.item:getColor(id)) or -1 end)
      pcall(function() p1 = tonumber(xyd.tables.item:getPara1(id)) or 0 end)
      if c == wantColor then
        if name == 'random' then
          table.insert(ids, id)
        elseif tostring(p1) == tostring(name) then
          table.insert(ids, id)
        end
      end
    end
  end)
  if not ok or #ids == 0 then return nil end
  return ids[math.random(1, #ids)]
end

function doGemsTick(st)
  local g = GEMS
  if not botFlagExists() then g.pendingAt = 0; g.tries = 0; return end
  if not st or st.gems ~= true then g.pendingAt = 0; g.tries = 0; return end
  if not gameReady() then return end

  if st.gems_color and st.gems_color ~= '' then g.grade = tostring(st.gems_color) end
  if st.gems_name and st.gems_name ~= '' then g.name = tostring(st.gems_name) end

  local m = gemsModel()
  if not m then
    saveStatus('gems', false, T('status.gems.no_model'), 'error')
    return
  end

  local loaded = false
  pcall(function() loaded = (m:isInfoLoaded() == true) end)
  if not loaded then
    if Time.time - (g.loadAt or 0) > 3 then
      g.loadAt = Time.time
      pcall(function()
        local msg = nil
        if messages_pb.get_workshop_info_req then
          msg = messages_pb.get_workshop_info_req()
        end
        if msg then
          xyd.Backend.get():request(xyd.mid.GET_WORKSHOP_INFO, msg)
        end
      end)
      log('GEMS: request info')
    end
    saveStatus('gems', true, T('status.gems.loading'), 'running')
    return
  end

  if g.pendingAt and g.pendingAt > 0 then
    if Time.time - g.pendingAt < 1.5 then
      saveStatus('gems', true, T('status.gems.wait'), 'running')
      return
    end
    g.pendingAt = 0
  end

  local ordered, real, maxPos = {}, {}, 0
  pcall(function() ordered = m:getOrderedItems() or {} end)
  pcall(function() real = m:getRealOrderedItems() or {} end)
  pcall(function()
    maxPos = tonumber(m:getCanUseMaxPosition()) or tonumber(m:getMaxPosition()) or 0
  end)

  -- 1) забрать готовые (в очереди есть завершённые предметы)
  if #real < #ordered then
    local ok, err = pcall(function()
      local msg = messages_pb.speedup_produce_material_req()
      xyd.Backend.get():request(xyd.mid.GET_FINISHED_MATERIALS, msg)
    end)
    if ok then g.pendingAt = Time.time else log('GEMS: collect err ' .. tostring(err)) end
    log('GEMS: collect finished=' .. tostring(#ordered - #real))
    saveStatus('gems', true, T('status.gems.collect'), 'running')
    return
  end

  -- 2) заполнить свободные слоты
  if #ordered < maxPos then
    if #ordered == g.lastCnt then
      g.tries = (g.tries or 0) + 1
    else
      g.tries = 0
      g.lastCnt = #ordered
    end
    if g.tries >= 4 then
      log('GEMS: no progress, stop')
      saveStatus('gems', false, T('status.gems.err'), 'error')
      return
    end
    local item = gemsPickItem(g.name, g.grade)
    if not item then
      log('GEMS: no item name=' .. tostring(g.name) .. ' grade=' .. tostring(g.grade))
      saveStatus('gems', false, T('status.gems.no_item'), 'error')
      return
    end
    local ok, err = pcall(function()
      local msg = messages_pb.add_material_req()
      msg.item_id = item
      xyd.Backend.get():request(xyd.mid.ADD_MATERIAL, msg)
    end)
    if ok then g.pendingAt = Time.time else log('GEMS: add err ' .. tostring(err)) end
    log('GEMS: add item=' .. tostring(item) .. ' name=' .. tostring(g.name)
        .. ' grade=' .. tostring(g.grade) .. ' (' .. tostring(#ordered) .. '/' .. tostring(maxPos) .. ')')
    saveStatus('gems', true, T('status.gems.fill', #ordered, maxPos), 'running')
    return
  end

  -- 3) очередь заполнена — готово
  g.tries = 0
  g.lastCnt = #ordered
  saveStatus('gems', true, T('status.gems.full', #ordered, maxPos), 'success')
end



-- ===== АКТИВНЫЕ НАВЫКИ ЛИДЕРА (Безумный грабёж 622100, Богатый урожай 610700, Энергичность 622300) =====
ACTS = ACTS or {}
ACTS.sentAt = ACTS.sentAt or 0
ACTS.used = ACTS.used or {}
ACTS.errAt = ACTS.errAt or 0
ACTS.reqAt = ACTS.reqAt or 0

function actsModel()
  local m = nil
  pcall(function() m = xyd.ModelManager.get():loadModel(xyd.ModelType.LORDSKILL) end)
  return m
end

function actsSkillName(id)
  local nm = ""
  pcall(function() nm = __(tostring(id)) end)
  if type(nm) ~= 'string' or nm == '' or nm == tostring(id) then nm = tostring(id) end
  return nm
end

function actsList(st)
  local ids = {}
  local s = tostring(st.active_skills_list or '')
  for v in string.gmatch(s, '(%d+)') do table.insert(ids, tonumber(v)) end
  return ids
end

function doActiveSkillsTick(st)
  local a = ACTS
  if not botFlagExists() then a.sentAt = 0; a.used = {}; a.errAt = 0; a.reqAt = 0; return end
  if not st or st.active_skills ~= true then a.sentAt = 0; a.used = {}; a.errAt = 0; a.reqAt = 0; return end
  if not gameReady() then return end

  local m = actsModel()
  if not m then
    saveStatus('active_skills', false, T('status.active_skills.no_model'), 'error')
    return
  end

  local ids = actsList(st)
  if #ids == 0 then
    saveStatus('active_skills', false, T('status.active_skills.none'), 'error')
    return
  end

  -- один раз за визит: таланты (выученные навыки) + инфо активных навыков (КД)
  if (a.reqAt or 0) == 0 then
    pcall(function()
      xyd.Backend.get():request(xyd.mid.GET_TALENT_INFO, messages_pb.get_talent_info_req())
      xyd.Backend.get():request(xyd.mid.GET_SKILL_INFO, messages_pb.get_skill_info_req())
    end)
    a.reqAt = Time.time
    log('ACTSK: request info')
    saveStatus('active_skills', true, T('status.active_skills.loading'), 'running')
    return
  end
  if Time.time - a.reqAt < 2 then
    saveStatus('active_skills', true, T('status.active_skills.loading'), 'running')
    return
  end

  -- ждём ответа на USE_SKILL
  if a.sentAt > 0 then
    if Time.time - a.sentAt < 1.5 then
      saveStatus('active_skills', true, T('status.active_skills.wait'), 'running')
      return
    end
    a.sentAt = 0
  end

  local now = tonumber(xyd.getServerTime()) or 0
  local learned = {}
  pcall(function()
    for _, v in ipairs(m:getAllActiveSkillIDs() or {}) do learned[tonumber(v)] = true end
  end)

  do
    local lst = {}
    for k, _ in pairs(learned) do table.insert(lst, tostring(k)) end
    log('ACTSK: learned={' .. table.concat(lst, ',') .. '} now=' .. tostring(now))
  end

  local readyId = nil
  for _, id in ipairs(ids) do
    if learned[id] and not a.used[id] then
      local info = nil
      pcall(function() info = m:getActiveSkillInfoByID(id) end)
      local cd = 0
      if info then pcall(function() cd = tonumber(info:getCdTime()) or 0 end) end
      local okUse = (cd <= now)
      log('ACTSK: id=' .. tostring(id) .. ' learned=' .. tostring(learned[id] == true)
          .. ' cd=' .. tostring(cd) .. ' now=' .. tostring(now))
      -- «Энергичность» не используем, если энергия уже на максимуме (как в игре)
      if okUse and id == 622300 then
        pcall(function()
          local pm = playerModel()
          local maxE = tonumber(xyd.tables.misc:getMaxTili()) or 0
          if maxE > 0 and tonumber(pm:getTili()) >= maxE then okUse = false end
        end)
      end
      if okUse and (Time.time - a.errAt > 60) then
        readyId = id
        break
      end
    end
  end

  if not readyId then
    local usedNames = {}
    for id, _ in pairs(a.used) do table.insert(usedNames, actsSkillName(id)) end
    local cdNames = {}
    for _, id in ipairs(ids) do
      if learned[id] then
        local info = nil
        pcall(function() info = m:getActiveSkillInfoByID(id) end)
        local cd = 0
        if info then pcall(function() cd = tonumber(info:getCdTime()) or 0 end) end
        if cd > now then table.insert(cdNames, actsSkillName(id)) end
      end
    end
    local txt
    if #usedNames > 0 then
      txt = T('status.active_skills.done', table.concat(usedNames, ', '))
      if #cdNames > 0 then
        txt = txt .. ' · ' .. T('status.active_skills.cd_list', table.concat(cdNames, ', '))
      end
    elseif #cdNames > 0 then
      txt = T('status.active_skills.cd') .. ': ' .. table.concat(cdNames, ', ')
    else
      txt = T('status.active_skills.cd')
    end
    saveStatus('active_skills', true, txt, 'success')
    return
  end

  local ok, err = pcall(function()
    local msg = messages_pb.use_skill_req()
    msg.skill_id = readyId
    msg.is_season_talent = false
    xyd.Backend.get():request(xyd.mid.USE_SKILL, msg)
  end)
  if ok then
    a.sentAt = Time.time
    a.used[readyId] = true
    log('ACTSK: use ' .. tostring(readyId) .. ' (' .. actsSkillName(readyId) .. ')')
    saveStatus('active_skills', true, T('status.active_skills.use', actsSkillName(readyId)), 'running')
  else
    a.errAt = Time.time
    log('ACTSK: use err ' .. tostring(err))
    saveStatus('active_skills', false, T('status.active_skills.err'), 'error')
  end
end




-- Тик возврата войск с добычи: боту уходит ближайший возврат (остаток секунд по серверному времени)
function doGatherReturnTick(st)
  if not botFlagExists() then return end
  if not gameReady() then return end
  if Time.time - (GATHER_RET_LAST or 0) < 5 then return end
  GATHER_RET_LAST = Time.time
  local best, bx, by = nil, nil, nil
  local ok = pcall(function()
    local m = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_MARCH)
    local infos = m:getMarchAllInfos() or {}
    local now = xyd.getServerTime()
    for _, info in pairs(infos) do
      if info:getMarchType() == xyd.MarchType.TO_RESOURCE
      and info:getDirection() == xyd.MarchDirection.BACK then
        local rem = info:getEndTime() - now
        if rem and (best == nil or rem < best) then
          best = rem
          bx = info:getToX()
          by = info:getToY()
        end
      end
    end
  end)
  if not ok then return end
  if best then
    log('GATHER_RET: nearest return ' .. tostring(math.floor(best)) .. 's')
    saveStatus('gather_return', true, 'возврат через ' .. tostring(math.floor(best)) .. 'с', 'running',
      { remain = math.floor(best), x = tonumber(bx) or 0, y = tonumber(by) or 0 })
  else
    saveStatus('gather_return', false, 'нет возврата', 'idle')
  end
end

-- Тик «Прочее»: бесплатные вытяжки модификаций (обычная и особая лотереи)
function doCarmodLotteryTick(st)
  if not CARMOD_LOT_DBG then CARMOD_LOT_DBG = 0 end
  if Time.time - CARMOD_LOT_DBG > 30 then
    CARMOD_LOT_DBG = Time.time
    log('CARMOD_LOTTERY: enter st=' .. tostring(st and st.carmod_lottery) .. ' boton=' .. tostring(botFlagExists()) .. ' game=' .. tostring(gameReady()))
  end
  if not botFlagExists() then return end
  if not st or st.carmod_lottery ~= true then return end
  if not gameReady() then return end
  if Time.time - (CARMOD_LOT_LAST or 0) < 60 then return end
  CARMOD_LOT_LAST = Time.time
  local ok, err = pcall(function()
    local cm = xyd.ModelManager.get():loadModel(xyd.ModelType.CARMOD)
    log('CARMOD_LOTTERY: tick model=' .. tostring(cm) .. ' got=' .. tostring(cm and cm.carmodInfoGot_))
    if not cm or not cm.carmodInfoGot_ then return end
    local drew = {}
    for _, lt in ipairs({1, 2}) do
      local fi = (cm.freeTimeInfoByLType_ and cm.freeTimeInfoByLType_[lt]) or {}
      local last = fi.lastFreeTime or 0
      local iv = cm.freeTimeIntervals_ and cm.freeTimeIntervals_[lt]
      local ready = iv and xyd.isTimeUp(xyd.getServerTime(), last + iv)
      if lt == 1 and ready then
        local maxd = cm.ltype1MaxFreeTimePerDay_ or 0
        if maxd <= (fi.todayFreeTimes or 0) then ready = false end
      end
      if ready then
        cm:requestLottery(lt, 1, true)
        table.insert(drew, tostring(lt))
      end
    end
    if #drew > 0 then
      saveStatus('carmod_lottery', true, 'бесплатные вытяжки: ' .. table.concat(drew, ','), 'running')
      log('CARMOD_LOTTERY: free types=' .. table.concat(drew, ','))
    else
      saveStatus('carmod_lottery', true, 'бесплатных вытяжек нет', 'success')
    end
  end)
  if not ok then log('CARMOD_LOTTERY: err ' .. tostring(err)) end
end

-- ===== AUTO-BUILDING (bot feature) =====
MOD_BUILDING_AUTO = (function()
-- Режимы:
--   all       : Вилла + все текущие здания (и ресурсные на вырост) до building_villa_target
--   resources : только реально производящие ресурсы здания до текущего уровня Виллы
local BUI_ALL_ORDER = {101, 301, 401, 402, 405, 103, 105, 107, 202, 201, 303, 406, 104, 108, 203, 204, 205,
  102, 106, 109, 110, 138, 151, 206, 302, 403, 404, 407, 408, 409, 410, 411, 412, 413, 414, 415, 416, 417}

-- дополняем базу всеми типами городских зданий из игры, включая будущие
do
  local seen = {}
  for _, cat in ipairs(BUI_ALL_ORDER) do seen[cat] = true end
  local extra = {}
  if xyd and xyd.CityBuildingType then
    for _, v in pairs(xyd.CityBuildingType) do
      if type(v) == "number" and v > 0 and not seen[v] then
        extra[#extra + 1] = v
      end
    end
  end
  table.sort(extra)
  for _, v in ipairs(extra) do
    BUI_ALL_ORDER[#BUI_ALL_ORDER + 1] = v
    seen[v] = true
  end
end
local BUI_RES_ORDER = {401, 402, 403, 404, 407, 408, 412, 417}
-- Числовые значения ResourceType: 1 дерево, 2 еда, 3 железо, 4 мифрил.
-- Не обращаемся к xyd.ResourceType на верхнем уровне: при загрузке menu.lua
-- этот глобал ещё может быть не инициализирован.
local BUI_RESOURCE_TYPES = {
  { rt = 1, name = "дерево" },
  { rt = 2, name = "еда" },
  { rt = 3, name = "железо" },
  { rt = 4, name = "мифрил" },
}
-- наборы ресурсов: 21050017..21050020 (1..4 уровень)
local BUI_RESOURCE_BUNDLES = {
  { id = 21050017, amounts = { [1] = 1000, [2] = 1000 } },
  { id = 21050018, amounts = { [1] = 2800, [2] = 2800, [3] = 400 } },
  { id = 21050019, amounts = { [1] = 6100, [2] = 6100, [3] = 500, [4] = 200 } },
  { id = 21050020, amounts = { [1] = 30500, [2] = 30500, [3] = 2500, [4] = 1000 } },
}
local BUI_LAST_TICK = 0
local BUI_SECOND_TRY = 0
local BUI_NO_ITEM_LOGGED = false
local BUI_STATUS_SENT = {}
local BUI_STATUS_AT = {}
local BUI_STARTED = {}
local BUI_PENDING = {}
local BUI_RESOURCE_WAIT = nil
local BUI_LAST_ERROR = ""
local BUI_DONE_LOGGED = false
local BUI_LAST_LOG = 0

local function bui_mode_resources(st)
  local m = tostring((st and st.building_mode) or "all"):lower()
  return m == "resources" or m == "resource" or m == "resources_only" or m == "only_resources"
end

local function bui_add(list, seen, cat)
  cat = tonumber(cat) or 0
  if cat > 0 and not seen[cat] then
    seen[cat] = true
    list[#list + 1] = cat
  end
end

local function bui_add_list(list, seen, src)
  if type(src) == "table" then
    for _, cat in ipairs(src) do bui_add(list, seen, cat) end
  end
end

local function bui_current_categories(bm, tbl)
  local list, seen = {}, {}
  for _, info in pairs(bm:getAllBuildingInfos() or {}) do
    local cat = 0
    pcall(function() cat = tbl:getCategory(info:getRealTableID()) end)
    bui_add(list, seen, cat)
  end
  table.sort(list)
  return list
end

local function bui_current_res_categories(bm, tbl)
  local list, seen = {}, {}
  for _, info in pairs(bm:getAllBuildingInfos() or {}) do
    local typ = nil
    pcall(function() typ = info:getCategory() end)
    if typ and xyd.CATEGORY_TO_RES_KEY and xyd.CATEGORY_TO_RES_KEY[typ] then
      local cat = 0
      pcall(function() cat = tbl:getCategory(info:getRealTableID()) end)
      bui_add(list, seen, cat)
    end
  end
  table.sort(list)
  return list
end

local function bui_targets(bm, tbl, st)
  local list, seen = {}, {}
  if bui_mode_resources(st) then
    bui_add_list(list, seen, BUI_RES_ORDER)
    for typ, key in pairs(xyd.CATEGORY_TO_RES_KEY or {}) do
      if key then bui_add(list, seen, typ) end
    end
    bui_add_list(list, seen, bui_current_res_categories(bm, tbl))
  else
    bui_add_list(list, seen, BUI_ALL_ORDER)
    bui_add_list(list, seen, BUI_RES_ORDER)
    for typ, key in pairs(xyd.CATEGORY_TO_RES_KEY or {}) do
      if key then bui_add(list, seen, typ) end
    end
    bui_add_list(list, seen, bui_current_categories(bm, tbl))
  end
  return list
end

local function bui_level(tbl, rid)
  local ok, v = pcall(function() return tbl:getLevel(rid) end)
  if ok then return tonumber(v) or 0 end
  return 0
end

local function bui_cat_level(bm, tbl, cat)
  local max = 0
  for _, info in pairs(bm:getAllBuildingInfos() or {}) do
    local rid = info:getRealTableID()
    local c = 0
    pcall(function() c = tbl:getCategory(rid) end)
    if c == cat then
      local l = bui_level(tbl, rid)
      if l > max then max = l end
    end
  end
  return max
end

local function bui_target_level(bm, tbl, st)
  if bui_mode_resources(st) then
    return bui_cat_level(bm, tbl, 101)
  end
  local target = tonumber(st and st.building_villa_target) or 5
  if target < 1 then target = 1 end
  return target
end

local function bui_dep_order(bm, tbl, targets, targetLevel)
  local cur, villaRid = {}, nil
  for _, info in pairs(bm:getAllBuildingInfos() or {}) do
    local rid = info:getRealTableID()
    local c, l = 0, 0
    pcall(function() c = tbl:getCategory(rid) end)
    l = bui_level(tbl, rid)
    if c > 0 and l > (cur[c] or 0) then cur[c] = l end
    if c == 101 then villaRid = rid end
  end

  -- Приоритет 1: то, что нужно именно для следующей прокачки Виллы.
  -- Приоритет 2: сама Вилла. Приоритет 3: остальные будущие требования
  -- Виллы. Приоритет 4: прочие зависимости всех остальных зданий.
  local urgent, villaFuture = {}, {}
  local function mark_reqs(set, id)
    local ok, req = pcall(function() return tbl:getRequireBuilding(id) end)
    if ok and req then
      for _, rr in ipairs(req) do
        if type(rr) == "number" and rr > 0 then
          local c, l = 0, 0
          pcall(function() c = tbl:getCategory(rr) end)
          pcall(function() l = tbl:getLevel(rr) end)
          if c > 0 and l > 0 and (cur[c] or 0) < l then set[c] = true end
        end
      end
    end
  end
  if villaRid then
    local vnext = tbl:getNextBuilding(villaRid)
    if vnext and (cur[101] or 0) < targetLevel then mark_reqs(urgent, vnext) end
    local ids = nil
    pcall(function() ids = tbl:getCategoryIDs(101) end)
    local byLvl = {}
    for _, id in ipairs(ids or {}) do
      local lv = bui_level(tbl, id)
      if lv > 0 then byLvl[lv] = id end
    end
    for lv = (cur[101] or 0) + 1, targetLevel do
      local id = byLvl[lv]
      if not id then break end
      mark_reqs(villaFuture, id)
    end
  end

  local needed = {}
  for _, cat in ipairs(targets or {}) do
    local ids = nil
    pcall(function() ids = tbl:getCategoryIDs(cat) end)
    if ids and #ids > 0 then
      local byLvl = {}
      for _, id in ipairs(ids) do
        local lv = bui_level(tbl, id)
        if lv > 0 and (not byLvl[lv] or id > byLvl[lv]) then byLvl[lv] = id end
      end
      local startLvl = (cur[cat] or 0) + 1
      for lv = startLvl, targetLevel do
        local id = byLvl[lv]
        if not id then break end
        local ok, req = pcall(function() return tbl:getRequireBuilding(id) end)
        if ok and req then
          for _, rr in ipairs(req) do
            if type(rr) == "number" and rr > 0 then
              local c, l = 0, 0
              pcall(function() c = tbl:getCategory(rr) end)
              pcall(function() l = tbl:getLevel(rr) end)
              if c > 0 and l > 0 and (cur[c] or 0) < l then
                needed[c] = true
              end
            end
          end
        end
      end
    end
  end

  local urgentList, villaList, futureList, dep, rest = {}, {}, {}, {}, {}
  for _, cat in ipairs(targets or {}) do
    if urgent[cat] then
      urgentList[#urgentList + 1] = cat
    elseif cat == 101 then
      villaList[#villaList + 1] = cat
    elseif villaFuture[cat] then
      futureList[#futureList + 1] = cat
    elseif needed[cat] then
      dep[#dep + 1] = cat
    else
      rest[#rest + 1] = cat
    end
  end
  local out = {}
  for _, list in ipairs({ urgentList, villaList, futureList, dep, rest }) do
    for _, cat in ipairs(list) do out[#out + 1] = cat end
  end
  return out
end

local function bui_target_infos(bm, tbl, targets)
  local order, seen = {}, {}
  for i, cat in ipairs(targets) do
    cat = tonumber(cat) or 0
    if cat > 0 and not seen[cat] then
      seen[cat] = true
      order[cat] = i
    end
  end
  local list = {}
  for _, info in pairs(bm:getAllBuildingInfos() or {}) do
    local rid = info:getRealTableID()
    local cat = 0
    pcall(function() cat = tbl:getCategory(rid) end)
    if order[cat] then
      list[#list + 1] = {
        info = info,
        cat = cat,
        ord = order[cat],
        lvl = bui_level(tbl, rid),
        id = info:getID(),
      }
    end
  end
  table.sort(list, function(a, b)
    if a.ord ~= b.ord then return a.ord < b.ord end
    if a.lvl ~= b.lvl then return a.lvl < b.lvl end
    return tostring(a.id) < tostring(b.id)
  end)
  return list
end

local function bui_count_free_workers(pm, bm)
  local hired, flags = 0, 0
  for i = 1, 2 do
    local wi = pm:getWorkerInfoByID(i)
    if wi and wi:isHired() then
      hired = hired + 1
      local working = false
      pcall(function() working = wi:isWorking() end)
      if working then flags = flags + 1 end
    end
  end
  local busySet, busy = {}, 0
  for _, info in pairs(bm:getAllBuildingInfos() or {}) do
    if info:getStatus() == xyd.CityBuildingStatus.BUILD then
      local wid = 0
      pcall(function() wid = tonumber(info:getWorkerID()) or 0 end)
      if wid > 0 and not busySet[wid] then
        busySet[wid] = true
        busy = busy + 1
      end
    end
  end
  if flags > busy then busy = flags end
  local free = hired - busy
  if free < 0 then free = 0 end
  return free
end

local function bui_requirements_met(bm, tbl, nextID)
  local ok, req = pcall(function() return tbl:getRequireBuilding(nextID) end)
  if not ok or not req then return true end
  for _, rid in ipairs(req) do
    if type(rid) == "number" and rid > 0 then
      local c, l = 0, 0
      pcall(function() c = tbl:getCategory(rid) end)
      pcall(function() l = tbl:getLevel(rid) end)
      if c and c > 0 and l and l > 0 and bui_cat_level(bm, tbl, c) < l then
        return false, c, l
      end
    end
  end
  return true
end

local function bui_need(pm, tbl, nextID, rt)
  local need, have = 0, 0
  -- getResourceByKey возвращает 2 значения; скобки важны, иначе второй
  -- результат уходит в tonumber как основание системы счисления и даёт 0
  pcall(function() need = tonumber((tbl:getResourceByKey(nextID, rt))) or 0 end)
  pcall(function() have = tonumber((pm:getResourceByKey(rt))) or 0 end)
  return need, have
end

local function bui_afford(pm, tbl, nextID)
  for _, spec in ipairs(BUI_RESOURCE_TYPES) do
    local need, have = bui_need(pm, tbl, nextID, spec.rt)
    if need > 0 and have < need then return false, spec.rt, need, have end
  end
  return true
end

local function bui_is_free_panel(id)
  local open = false
  pcall(function()
    open = xyd.PanelManager.get():isOpen(xyd.PanelType.FREE_TIME, id)
  end)
  return open == true
end

local function bui_upgrade_no_fake(id)
  local bs = xyd.BuildingScene.get()
  local orig = bs.needDispatchFakeBuildingEvent
  bs.needDispatchFakeBuildingEvent = function() return false end
  local ok, err = pcall(function() bs:upgradeBuilding(id) end)
  bs.needDispatchFakeBuildingEvent = orig
  return ok, err
end

local function bui_free_no_fake(id)
  local bs = xyd.BuildingScene.get()
  local orig = bs.needDispatchFakeBuildingEvent
  bs.needDispatchFakeBuildingEvent = function() return false end
  local ok, err = pcall(function() bs:freeBuilding(id) end)
  bs.needDispatchFakeBuildingEvent = orig
  return ok, err
end

local function bui_resource_items_by_type(pm, deficits)
  local bp = pm:getBackpack()
  local byRes = {}
  local it = xyd.tables.item
  for _, v in ipairs(bp:getItems() or {}) do
    local id = tonumber(v.itemID) or 0
    local num = tonumber(v.itemNum) or 0
    if id > 0 and num > 0 then
      local typ, p1, amt = 0, nil, 0
      pcall(function()
        typ = it:getType(id)
        p1 = it:getPara1(id)
        amt = tonumber((it:getPara2(id))) or 0
      end)
      local rt = p1 and xyd.ITEM_RESOURCE_TO_RES_TYPE[p1]
      if typ == xyd.ItemType.RESOURCE and rt and deficits[rt] and amt > 0 then
        byRes[rt] = byRes[rt] or {}
        byRes[rt][#byRes[rt] + 1] = { id = id, num = num, amount = amt }
      end
    end
  end
  for _, arr in pairs(byRes) do
    table.sort(arr, function(a, b) return a.amount < b.amount end)
  end
  return byRes, bp
end

-- Покрывает нехватку ресурсов предметами из сумки. Если инвентаря не хватает
-- на покрытие всей нехватки, предметы не расходуются (all-or-nothing).
local function bui_cover_resource_needs(pm, needs, tag)
  local deficits, any = {}, false
  for _, spec in ipairs(BUI_RESOURCE_TYPES) do
    local rt = spec.rt
    local need = tonumber(needs and needs[rt]) or 0
    if need > 0 then
      local have = 0
      pcall(function() have = tonumber((pm:getResourceByKey(rt))) or 0 end)
      if have < need then
        deficits[rt] = need - have
        any = true
      end
    end
  end
  if not any then return false end

  local rem = {}
  for rt, d in pairs(deficits) do rem[rt] = d end
  local byRes, bp = bui_resource_items_by_type(pm, deficits)
  local plan = {}
  local function add(id, n) plan[id] = (plan[id] or 0) + n end

  for _, spec in ipairs(BUI_RESOURCE_TYPES) do
    local rt = spec.rt
    local d = rem[rt] or 0
    if d > 0 then
      for _, it in ipairs(byRes[rt] or {}) do
        if d <= 0 then break end
        local n = math.ceil(d / it.amount)
        if n > it.num then n = it.num end
        if n > 0 then
          add(it.id, n)
          d = d - n * it.amount
        end
      end
      rem[rt] = d
    end
  end

  local anyRem = false
  for _, d in pairs(rem) do if d > 0 then anyRem = true end end
  if anyRem then
    for _, b in ipairs(BUI_RESOURCE_BUNDLES) do
      local avail = tonumber((bp:getItemNum(b.id))) or 0
      local needIt = false
      for rt, amt in pairs(b.amounts) do
        if amt > 0 and (rem[rt] or 0) > 0 then needIt = true end
      end
      if needIt and avail > 0 then
        local useN = 0
        for rt, amt in pairs(b.amounts) do
          if amt > 0 and (rem[rt] or 0) > 0 then
            useN = math.max(useN, math.ceil(rem[rt] / amt))
          end
        end
        if useN > avail then useN = avail end
        if useN > 0 then
          add(b.id, useN)
          for rt, amt in pairs(b.amounts) do
            if amt > 0 and (rem[rt] or 0) > 0 then
              rem[rt] = rem[rt] - useN * amt
            end
          end
        end
      end
    end
  end

  if next(plan) == nil then return false end
  for _, d in pairs(rem) do
    if d > 0 then return false end
  end

  local okAll = true
  for id, n in pairs(plan) do
    local ok, err = pcall(function() xyd.ItemScene.get():useItem(id, n) end)
    log((tag or 'MOD') .. ': resource_item id=' .. tostring(id) .. ' num=' .. tostring(n) ..
      ' ok=' .. tostring(ok) .. ' err=' .. tostring(err))
    if not ok then okAll = false end
  end
  return okAll
end

local function bui_use_resources_for(pm, tbl, nextID)
  local needs = {}
  for _, spec in ipairs(BUI_RESOURCE_TYPES) do
    local need = bui_need(pm, tbl, nextID, spec.rt)
    if need > 0 then needs[spec.rt] = need end
  end
  return bui_cover_resource_needs(pm, needs, 'BUILDING')
end

local function bui_try_second_builder(pm, st, nowSrv)
  if not (st and st.building_second_builder == true) then return end
  local wi2 = pm:getWorkerInfoByID(2)
  if not wi2 then return end
  local hired = false
  pcall(function() hired = wi2:isHired() end)
  if hired then return end
  local bp = pm:getBackpack()
  local count = 0
  pcall(function() count = tonumber(bp:getItemNum(21010001)) or 0 end)
  if count < 1 then
    if not BUI_NO_ITEM_LOGGED then
      BUI_NO_ITEM_LOGGED = true
      log('BUILDING: second builder item not found (21010001)')
    end
    return
  end
  BUI_NO_ITEM_LOGGED = false
  if nowSrv < (BUI_SECOND_TRY or 0) then return end
  BUI_SECOND_TRY = nowSrv + 60
  local ok, err = pcall(function()
    local msg = messages_pb.use_resource_item_req()
    msg.item_id = 21010001
    msg.item_num = 1
    xyd.Backend.get():request(xyd.mid.USE_RESOURCE_ITEM, msg)
  end)
  log('BUILDING: second builder use item=21010001 count=' .. tostring(count) ..
    ' ok=' .. tostring(ok) .. ' err=' .. tostring(err))
end

local function bui_lname(tbl, rid)
  local name = ""
  pcall(function()
    local k = tbl:getName(rid)
    if k and k ~= "" then
      local ok, v = pcall(function() return __(k) end)
      if ok and type(v) == "string" and v ~= "" then name = v end
    end
  end)
  if name == "" then return "здание" end
  return name
end

local function bui_missing_resources(pm, tbl, nextID)
  local parts = {}
  for _, spec in ipairs(BUI_RESOURCE_TYPES) do
    local need, have = bui_need(pm, tbl, nextID, spec.rt)
    if need > 0 and have < need then
      parts[#parts + 1] = spec.name .. " " .. tostring(math.floor(have)) .. "/" .. tostring(math.floor(need))
    end
  end
  if #parts > 0 then return table.concat(parts, ", ") end
  return nil
end

local function bui_requirement_block(bm, tbl, nextID)
  local ok, req = pcall(function() return tbl:getRequireBuilding(nextID) end)
  if not ok or not req then return nil end
  for _, rid in ipairs(req) do
    if type(rid) == "number" and rid > 0 then
      local c, l = 0, 0
      pcall(function() c = tbl:getCategory(rid) end)
      pcall(function() l = tbl:getLevel(rid) end)
      if c > 0 and l > 0 then
        local have = bui_cat_level(bm, tbl, c)
        if have < l then
          return {
            name = bui_lname(tbl, rid),
            target = bui_lname(tbl, nextID),
            level = l,
            have = have,
            installed = have > 0,
          }
        end
      end
    end
  end
  return nil
end

local function bui_fmt_sec(sec)
  sec = math.max(0, math.floor(tonumber(sec) or 0))
  return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

local function bui_wait_text(pm, remain)
  remain = math.max(0, tonumber(remain) or 0)
  if remain <= 120 then
    return "Ожидание завершения: осталось " .. bui_fmt_sec(remain)
  end
  local freeTime = 0
  pcall(function() freeTime = tonumber(pm:getBuildingFreeTime()) or 0 end)
  if freeTime > 0 and remain > freeTime and (remain - freeTime) <= 120 then
    return "Ожидание завершения: «Даром» через " .. bui_fmt_sec(remain - freeTime)
  end
  return nil
end

local function bui_worker_hired(pm, i)
  local hired = false
  local wi = pm and pm:getWorkerInfoByID(i)
  if wi then pcall(function() hired = wi:isHired() end) end
  return hired == true
end

local function bui_compute_statuses(pm, bm, tbl, targetInfos, targetLevel, st, nowSrv)
  if BUI_RESOURCE_WAIT and (nowSrv - (BUI_RESOURCE_WAIT.at or 0)) > 20 then
    BUI_RESOURCE_WAIT = nil
  end
  local done = #targetInfos > 0
  local pending = {}
  for _, ent in ipairs(targetInfos) do
    local info = ent.info
    local stt = info:getStatus()
    local lvl = bui_level(tbl, info:getRealTableID())
    if lvl < targetLevel or stt == xyd.CityBuildingStatus.BUILD then
      done = false
    end
    if stt == xyd.CityBuildingStatus.FREE and lvl < targetLevel then
      pending[#pending + 1] = ent
    end
  end

  local active, activeList = {}, {}
  for i = 1, 2 do
    local info = nil
    pcall(function() info = bm:getBuildingInfoByWorkerID(i) end)
    if info and info:getStatus() == xyd.CityBuildingStatus.BUILD then
      local rid = info:getRealTableID()
      local endT = 0
      pcall(function() endT = info:getEndTime() or 0 end)
      local rec = {
        id = info:getID(),
        rid = rid,
        lvl = bui_level(tbl, rid),
        name = bui_lname(tbl, rid),
        endT = endT,
      }
      active[i] = rec
      activeList[#activeList + 1] = rec
    end
  end

  local pendingStarts = {}
  for _, p in ipairs(BUI_PENDING or {}) do
    local isActive = false
    for _, rec in ipairs(activeList) do
      if rec.id == p.id then isActive = true; break end
    end
    if not isActive and nowSrv - (p.at or 0) <= 20 then
      pendingStarts[#pendingStarts + 1] = p
    end
  end
  BUI_PENDING = pendingStarts
  local pendingStartIdx = 0

  local item2 = 0
  local bp = nil
  pcall(function() bp = pm:getBackpack() end)
  if bp then pcall(function() item2 = tonumber(bp:getItemNum(21010001)) or 0 end) end

  local function all_done_row()
    return { ok = true, state = "success",
             text = "Все постройки в этом режиме завершены · уровень " .. tostring(targetLevel) }
  end

  local function active_row(rec)
    local remain = math.max(0, (rec.endT or 0) - nowSrv)
    local wt = bui_wait_text(pm, remain)
    if wt then return { ok = true, state = "running", text = wt } end
    local prefix = "Стройка ещё идёт: "
    local started = BUI_STARTED[rec.id]
    if started and nowSrv - started <= 45 then prefix = "Запущена постройка: " end
    return { ok = true, state = "success",
             text = prefix .. rec.name .. " · ур. " .. tostring(rec.lvl) }
  end

  local function pending_error(ent)
    local info = ent.info
    local rid = info:getRealTableID()
    local lvl = bui_level(tbl, rid)
    local nm = bui_lname(tbl, rid)
    local nextID = tbl:getNextBuilding(rid)
    if not nextID or nextID == -1 then
      return { ok = false, state = "error",
               text = "Неизвестная ошибка: нет следующего уровня для " .. nm }
    end
    local rb = bui_requirement_block(bm, tbl, nextID)
    if rb then
      local tgt = (rb.target ~= "" and rb.target) or nm
      if rb.installed then
        return { ok = false, state = "error",
                 text = "Не выполнены условия: для " .. tgt .. " нужен " .. rb.name ..
                   " (ур. " .. tostring(rb.level) .. ")" }
      end
      return { ok = false, state = "error",
               text = "Не выполнены условия: для " .. tgt .. " не установлен " .. rb.name }
    end
    local miss = bui_missing_resources(pm, tbl, nextID)
    if miss then
      return { ok = false, state = "error",
               text = "Не хватает ресурсов: " .. nm .. " · ур. " .. tostring(lvl) .. " — " .. miss }
    end
    if BUI_LAST_ERROR and BUI_LAST_ERROR ~= "" then
      return { ok = false, state = "error", text = "Неизвестная ошибка: " .. BUI_LAST_ERROR }
    end
    return { ok = false, state = "error",
             text = "Неизвестная ошибка: не удалось запустить строительство " .. nm }
  end

  local resWaitShown = false

  local function idle_row(worker)
    if not done and pendingStartIdx < #pendingStarts and bui_worker_hired(pm, worker) then
      pendingStartIdx = pendingStartIdx + 1
      local p = pendingStarts[pendingStartIdx]
      return { ok = true, state = "success",
               text = "Запущена постройка: " .. p.name .. " · ур. " .. tostring(p.lvl) }
    end
    if not done and not resWaitShown and BUI_RESOURCE_WAIT and
       bui_worker_hired(pm, worker) then
      resWaitShown = true
      return { ok = true, state = "running",
               text = "Пополняю ресурсы: " .. tostring(BUI_RESOURCE_WAIT.text or "ожидание") }
    end
    if not done and worker == 2 and st and st.building_second_builder == true then
      local hired = bui_worker_hired(pm, 2)
      if not hired and item2 < 1 then
        return { ok = false, state = "error",
                 text = "Не удалось запустить строителя: нет доступных предметов" }
      end
    end
    if not done and #pending > 0 then
      return pending_error(pending[1])
    end
    if not done and #activeList > 0 then
      local rec = activeList[1]
      return { ok = true, state = "success",
               text = "Стройка ещё идёт: " .. rec.name .. " · ур. " .. tostring(rec.lvl) }
    end
    if not done then
      if #targetInfos == 0 then
        return { ok = false, state = "error", text = "Неизвестная ошибка: нет целевых зданий" }
      end
      for _, ent in ipairs(targetInfos) do
        local info = ent.info
        local lvl = bui_level(tbl, info:getRealTableID())
        if lvl < targetLevel or info:getStatus() == xyd.CityBuildingStatus.BUILD then
          local nm = bui_lname(tbl, info:getRealTableID())
          return { ok = false, state = "error",
                   text = "Неизвестная ошибка: " .. nm .. " недоступно для строительства" }
        end
      end
      return { ok = false, state = "error", text = "Неизвестная ошибка: нет доступных построек" }
    end
    return all_done_row()
  end

  local r1 = active[1] and active_row(active[1]) or idle_row(1)
  local r2 = active[2] and active_row(active[2]) or idle_row(2)
  return done, r1, r2
end

local function bui_status_key(key, ok, text, state)
  local outText = tostring(text or "")
  if key == "building_1" or key == "building_2" then
    outText = outText .. " · " .. os.date("%H:%M:%S")
  end
  local sig = outText .. '|' .. tostring(state) .. '|' .. tostring(ok)
  local now = os.time()
  if BUI_STATUS_SENT[key] ~= sig or now - (BUI_STATUS_AT[key] or 0) >= 20 then
    BUI_STATUS_SENT[key] = sig
    BUI_STATUS_AT[key] = now
    saveStatus(key, ok, outText, state)
  end
end

local function doBuildingTick(st)
  if not (st and st.building == true) then return end
  if not gameReady() then return end
  local nowT = Time.time
  if nowT - (BUI_LAST_TICK or 0) < 15 then return end
  BUI_LAST_TICK = nowT
  BUI_LAST_ERROR = ""

  local pm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_PLAYER)
  local bm = xyd.ModelManager.get():loadModel(xyd.ModelType.BUILDING)
  local tbl = xyd.tables.buildings
  local bs = xyd.BuildingScene.get()
  if not pm or not bm or not bs then return end
  local nowSrv = xyd.getServerTime()
  local resMode = bui_mode_resources(st)
  local targets = bui_targets(bm, tbl, st)
  local targetLevel = bui_target_level(bm, tbl, st)
  if not resMode then
    targets = bui_dep_order(bm, tbl, targets, targetLevel)
  end
  local targetInfos = bui_target_infos(bm, tbl, targets)

  bui_try_second_builder(pm, st, nowSrv)

  local changed = false
  for id, info in pairs(bm:getAllBuildingInfos() or {}) do
    if info:getStatus() == xyd.CityBuildingStatus.BUILD then
      local button = bui_is_free_panel(id)
      local expired = info:getEndTime() <= nowSrv
      if button or expired then
        local ok, err = bui_free_no_fake(id)
        log('BUILDING: free id=' .. tostring(id) .. ' button=' .. tostring(button) ..
          ' expired=' .. tostring(expired) .. ' ok=' .. tostring(ok) .. ' err=' .. tostring(err))
        if ok then
          BUI_STARTED[id] = nil
        else
          BUI_LAST_ERROR = tostring(err or "")
        end
        changed = true
      end
    end
  end

  local freeCount = bui_count_free_workers(pm, bm)
  if nowT - (BUI_LAST_LOG or 0) >= 60 then
    BUI_LAST_LOG = nowT
    log('BUILDING: tick mode=' .. (resMode and 'resources' or 'all') ..
      ' target=' .. tostring(targetLevel) .. ' freeWorkers=' .. tostring(freeCount) ..
      ' buildings=' .. tostring(#targetInfos))
  end
  if freeCount > 0 then
    for _, ent in ipairs(targetInfos) do
      if freeCount <= 0 then break end
      local info = ent.info
      local rid = info:getRealTableID()
      local lvl = bui_level(tbl, rid)
      local targetNow = bui_target_level(bm, tbl, st)
      if info:getStatus() == xyd.CityBuildingStatus.FREE and lvl < targetNow then
        local nextID = tbl:getNextBuilding(rid)
        if nextID and nextID ~= -1 then
          local reqOk, rc, rl = bui_requirements_met(bm, tbl, nextID)
          if reqOk then
            local afford, rt, need, have = bui_afford(pm, tbl, nextID)
            if afford then
              local ok, err = bui_upgrade_no_fake(info:getID())
              log('BUILDING: start cat=' .. tostring(ent.cat) .. ' id=' .. tostring(info:getID()) ..
                ' from=' .. tostring(lvl) .. ' next=' .. tostring(nextID) .. ' ok=' .. tostring(ok) ..
                ' err=' .. tostring(err))
              if ok then
                freeCount = freeCount - 1
                changed = true
                BUI_RESOURCE_WAIT = nil
                BUI_STARTED[info:getID()] = nowSrv
                BUI_PENDING[#BUI_PENDING + 1] = {
                  id = info:getID(),
                  name = bui_lname(tbl, rid),
                  lvl = lvl,
                  at = nowSrv,
                }
              else
                BUI_LAST_ERROR = tostring(err or "")
              end
            else
              if BUI_RESOURCE_WAIT and (nowSrv - (BUI_RESOURCE_WAIT.at or 0)) <= 20 then
                -- уже отправили активацию предметов, ждём обновления ресурсов
                break
              end
              local missText = bui_missing_resources(pm, tbl, nextID)
              if bui_use_resources_for(pm, tbl, nextID) then
                BUI_RESOURCE_WAIT = { at = nowSrv, text = missText or "ресурсы" }
                log('BUILDING: resource_wait cat=' .. tostring(ent.cat) ..
                  ' missing=' .. tostring(missText))
                break
              end
              BUI_RESOURCE_WAIT = nil
              log('BUILDING: WAIT_RESOURCE cat=' .. tostring(ent.cat) .. ' res=' .. tostring(rt) ..
                ' have=' .. tostring(have) .. ' need=' .. tostring(need))
            end
          else
            log('BUILDING: WAIT_REQ cat=' .. tostring(ent.cat) .. ' needCat=' .. tostring(rc) ..
              ' needLvl=' .. tostring(rl))
          end
        end
      end
    end
  end

  local done, row1, row2 = bui_compute_statuses(pm, bm, tbl, targetInfos, targetLevel, st, nowSrv)
  bui_status_key('building_1', row1.ok, row1.text, row1.state)
  bui_status_key('building_2', row2.ok, row2.text, row2.state)

  local modeLabel = resMode and 'resources' or 'all'
  local hasBlue = (row1.state == 'running') or (row2.state == 'running')
  local rowError = (row1.state == 'error') or (row2.state == 'error')
  if #targetInfos == 0 then
    BUI_DONE_LOGGED = false
    bui_status_key('building', false, 'ошибка: нет целевых зданий', 'error')
  elseif hasBlue then
    BUI_DONE_LOGGED = false
    bui_status_key('building', true, 'ожидание завершения строительства', 'running')
  elseif rowError then
    BUI_DONE_LOGGED = false
    local errText = row1.state == 'error' and row1.text or row2.text
    bui_status_key('building', false, errText, 'error')
  elseif done then
    if not BUI_DONE_LOGGED then
      BUI_DONE_LOGGED = true
      log('BUILDING: ALL_DONE mode=' .. modeLabel .. ' target=' .. tostring(targetLevel))
    end
    bui_status_key('building', true, 'цели достигнуты (режим ' .. modeLabel .. ')', 'success')
  else
    BUI_DONE_LOGGED = false
    if changed then
      log('BUILDING: tick changed(' .. modeLabel .. ') target=' .. tostring(targetLevel))
    end
    bui_status_key('building', true, 'стройка идёт; новых действий сейчас нет', 'success')
  end
end
return {
  tick = doBuildingTick,
  off = function() BUI_LAST_TICK = 0 end,
  cover_resources = bui_cover_resource_needs,
}
end)()


MOD_INVEST_AUTO = (function()
  local INV_LAST_TICK = 0
  local INV_RES_WAIT = nil
  local INV_RES_SPECS = {
    { rt = 1, name = "дерево" },
    { rt = 2, name = "еда" },
    { rt = 3, name = "железо" },
    { rt = 4, name = "мифрил" },
  }

  local function inv_fmt(sec)
    sec = math.max(0, math.floor(tonumber(sec) or 0))
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = sec % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%d:%02d", m, s)
  end

  local function inv_localize(v, fallback)
    local s = tostring(v or "")
    if s == "" then return fallback end
    local ok, translated = pcall(function() return __(s) end)
    if ok and translated and tostring(translated) ~= "" then return tostring(translated) end
    return s
  end

  local function inv_tech_name(tech, id)
    local name = ""
    pcall(function()
      local cat = tech:getCategory(id)
      name = inv_localize(tech:getName(cat), "технология")
    end)
    if name == "" then name = "технология" end
    return name
  end

  local function inv_cat_name(tech, cat)
    local name = ""
    pcall(function() name = inv_localize(tech:getName(cat), "технология") end)
    if name == "" then name = "технология" end
    return name
  end

  local function inv_type_label(ftype)
    return inv_localize("TECH_FUNC_TYPE_" .. tostring(ftype), "категория " .. tostring(ftype))
  end

  local function inv_res_value(pm, rt)
    local v = 0
    pcall(function() v = tonumber((pm:getResourceByKey(rt))) or 0 end)
    return v
  end

  local function inv_cat_level(bm, tbl, cat)
    local max = 0
    for _, info in pairs(bm:getAllBuildingInfos() or {}) do
      local rid = info:getRealTableID()
      local c = 0
      pcall(function() c = tbl:getCategory(rid) end)
      if c == cat then
        local lv = 0
        pcall(function() lv = tonumber(tbl:getLevel(rid)) or 0 end)
        if lv > max then max = lv end
      end
    end
    return max
  end

  local function inv_academies(bm, tbl)
    local list = {}
    for _, info in pairs(bm:getAllBuildingInfos() or {}) do
      local rid = info:getRealTableID()
      local c = 0
      pcall(function() c = tbl:getCategory(rid) end)
      if c == 104 or c == 414 then
        list[#list + 1] = { info = info, cat = c }
      end
    end
    table.sort(list, function(a, b) return a.cat < b.cat end)
    return list
  end

  local function inv_active(acads, tech, nowSrv)
    local best = nil
    for _, a in ipairs(acads) do
      local sid, endT = 0, 0
      pcall(function()
        sid = tonumber(a.info:getStudyID()) or 0
        endT = tonumber(a.info:getEndTime()) or 0
      end)
      if sid > 0 then
        local remain = endT - nowSrv
        local cat = tech:getCategory(sid)
        local rec = {
          sid = sid,
          cat = cat,
          name = inv_tech_name(tech, sid),
          remain = remain,
          endT = endT,
          acad = a,
        }
        if not best or rec.remain > best.remain then best = rec end
      end
    end
    return best
  end

  local function inv_categories(tech, ftype)
    local ok, cats = pcall(function() return tech:getAllCategoriesByType(ftype) end)
    if not ok or not cats then return {} end
    local ok2, visible = pcall(function() return xyd.checkCanShowTech(cats) end)
    if ok2 and visible then cats = visible end
    return cats
  end

  local function inv_building_reason(bm, tbl, tech, nextID)
    local reqB = nil
    pcall(function() reqB = tech:getRequireBuildingID(nextID) end)
    if not reqB then return nil end
    local c, needLv, name = 0, 0, ""
    pcall(function()
      c = tbl:getCategory(reqB)
      needLv = tonumber(tbl:getLevel(reqB)) or 0
      name = inv_localize(tbl:getName(reqB), "здание")
    end)
    local have = inv_cat_level(bm, tbl, c)
    if have < needLv then
      return string.format("Недостаточный уровень здания: для %s нужен %s ур. %s (сейчас %s)",
        inv_tech_name(tech, nextID), name, tostring(needLv), tostring(have))
    end
    return nil
  end

  local function inv_tech_reason(tm, tech, nextID)
    local reqs = nil
    pcall(function() reqs = tech:getRequireTechIDs(nextID) end)
    for _, rid in ipairs(reqs or {}) do
      local c, lv = 0, 0
      pcall(function()
        c = tech:getCategory(rid)
        lv = tonumber(tech:getLevel(rid)) or 0
      end)
      if c > 0 and (tm:getTechLevel(c) or 0) < lv then
        return string.format("Не выполнены условия: для %s нужен %s ур. %s",
          inv_tech_name(tech, nextID), inv_cat_name(tech, c), tostring(lv))
      end
    end
    return nil
  end

  local function inv_select_tech(tm, tech, bm, tbl, ftype)
    local cats = inv_categories(tech, ftype)
    local firstBlocked = nil
    for _, cate in ipairs(cats) do
      local lv = tonumber(tm:getTechLevel(cate)) or 0
      local maxLv = tonumber(tech:getMaxLevelByCategory(cate)) or 0
      local nextID = tech:getIDByCategoryAndLevel(cate, lv + 1)
      if nextID and lv < maxLv then
        local possible = false
        pcall(function() possible = tm:isNextTechPossible(cate, lv, false) end)
        local cand = {
          cat = cate,
          lvl = lv,
          nextID = nextID,
          name = inv_cat_name(tech, cate),
          maxLv = maxLv,
        }
        if possible then return cand, nil, #cats end
        if not firstBlocked then firstBlocked = cand end
      end
    end
    return nil, firstBlocked, #cats
  end

  local function inv_extra_reason(pm, tech, nextID)
    local items = nil
    pcall(function() items = tech:getExtraItem(nextID) or {} end)
    local bp = pm:getBackpack()
    local parts = {}
    for _, it in ipairs(items or {}) do
      local id = tonumber(it.itemID or it[1]) or 0
      local need = tonumber(it.itemNum or it[2]) or 0
      if id > 0 and need > 0 then
        local have = 0
        pcall(function() have = tonumber((bp:getItemNum(id))) or 0 end)
        if have < need then
          local name = "предмет"
          pcall(function() name = inv_localize(xyd.tables.item:getName(id), "предмет") end)
          parts[#parts + 1] = name .. " " .. tostring(have) .. "/" .. tostring(need)
        end
      end
    end
    if #parts > 0 then return table.concat(parts, ", ") end
    return nil
  end

  local function inv_resource_info(pm, tech, nextID)
    local needs = {}
    pcall(function() needs = tech:getNeedResources(nextID) or {} end)
    local parts = {}
    for _, spec in ipairs(INV_RES_SPECS) do
      local need = tonumber(needs[spec.rt]) or 0
      if need > 0 then
        local have = inv_res_value(pm, spec.rt)
        if have < need then
          parts[#parts + 1] = spec.name .. " " .. tostring(math.floor(have)) ..
            "/" .. tostring(math.floor(need))
        end
      end
    end
    if #parts > 0 then return needs, table.concat(parts, ", ") end
    return needs, nil
  end

  local function inv_find_free_academy(acads, nowSrv)
    for _, a in ipairs(acads) do
      local st, sid = nil, 0
      pcall(function()
        st = a.info:getStatus()
        sid = tonumber(a.info:getStudyID()) or 0
      end)
      if st == xyd.CityBuildingStatus.FREE and sid == 0 then return a end
    end
    return nil
  end

  local function inv_tick(st)
    if not (st and st.investment == true) then return end
    if not gameReady() then return end
    local nowT = Time.time
    if nowT - (INV_LAST_TICK or 0) < 1 then return end
    INV_LAST_TICK = nowT

    local nowSrv = xyd.getServerTime()
    local ftype = tonumber(st.investment_type) or 2
    if ftype == 1 then
      local ok, newGuide = pcall(function() return xyd.GuideManagers.get():isNewSixthGuide() end)
      if ok and newGuide then ftype = 201 end
    end
    local typeLabel = inv_type_label(ftype)
    local pm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_PLAYER)
    local bm = xyd.ModelManager.get():loadModel(xyd.ModelType.BUILDING)
    local tm = xyd.ModelManager.get():loadModel(xyd.ModelType.TECH)
    local tech = xyd.tables.tech
    local tbl = xyd.tables.buildings
    if not pm or not bm or not tm or not tech or not tbl then return end

    local acads = inv_academies(bm, tbl)
    local active = inv_active(acads, tech, nowSrv)
    if active then
      INV_RES_WAIT = nil
      if active.remain <= 120 then
        saveStatus('investment', true,
          "Ожидание окончания инвестирования: " .. active.name ..
          " · осталось " .. inv_fmt(active.remain), "waiting")
      else
        saveStatus('investment', true,
          "Идёт инвестирование: " .. active.name ..
          " · осталось " .. inv_fmt(active.remain), "success")
      end
      return
    end

    local freeAcad = inv_find_free_academy(acads, nowSrv)
    if not freeAcad then
      INV_RES_WAIT = nil
      saveStatus('investment', false, "Центр инвестиций недоступен для инвестирования", "error")
      return
    end

    local cand, blocked, catCount = inv_select_tech(tm, tech, bm, tbl, ftype)
    if not cand then
      if not blocked then
        if catCount == 0 then
          saveStatus('investment', false,
            "Нет доступных исследований в категории «" .. typeLabel .. "»", "error")
        else
          saveStatus('investment', true,
            "Все инвестиции в категории «" .. typeLabel .. "» завершены", "success")
        end
        return
      end
      local reason = inv_building_reason(bm, tbl, tech, blocked.nextID) or
        inv_tech_reason(tm, tech, blocked.nextID) or
        ("Не выполнены условия для " .. tostring(blocked.name))
      saveStatus('investment', false, reason, "error")
      return
    end

    local buildReason = inv_building_reason(bm, tbl, tech, cand.nextID)
    if buildReason then
      saveStatus('investment', false, buildReason, "error")
      return
    end
    local techReason = inv_tech_reason(tm, tech, cand.nextID)
    if techReason then
      saveStatus('investment', false, techReason, "error")
      return
    end

    local extra = inv_extra_reason(pm, tech, cand.nextID)
    if extra then
      saveStatus('investment', false, "Не хватает предметов: " .. extra, "error")
      return
    end

    local needs, missing = inv_resource_info(pm, tech, cand.nextID)
    if missing then
      if INV_RES_WAIT and (nowSrv - (INV_RES_WAIT.at or 0)) <= 20 then
        saveStatus('investment', true, "Пополняю ресурсы: " .. tostring(INV_RES_WAIT.text), "running")
        return
      end
      if MOD_BUILDING_AUTO and MOD_BUILDING_AUTO.cover_resources and
         MOD_BUILDING_AUTO.cover_resources(pm, needs, 'INVEST') then
        INV_RES_WAIT = { at = nowSrv, text = missing }
        saveStatus('investment', true, "Пополняю ресурсы: " .. missing, "running")
        return
      end
      INV_RES_WAIT = nil
      saveStatus('investment', false,
        "Не хватает ресурсов: " .. cand.name .. " — " .. missing, "error")
      return
    end
    INV_RES_WAIT = nil

    local msg = messages_pb.start_research()
    msg.building_id = freeAcad.info:getID()
    msg.tech_id = cand.nextID
    local ok, err = pcall(function()
      xyd.Backend.get():request(xyd.mid.START_RESEARCH, msg)
    end)
    if not ok then
      saveStatus('investment', false,
        "Не удалось запустить инвестицию: " .. tostring(err), "error")
      return
    end
    log('INVEST: start cat=' .. tostring(cand.cat) .. ' tech=' .. tostring(cand.nextID) ..
      ' from=' .. tostring(cand.lvl) .. ' building=' .. tostring(freeAcad.info:getID()))
    saveStatus('investment', true,
      "Запущена инвестиция: " .. cand.name .. " · ур. " .. tostring(cand.lvl + 1) ..
      " (" .. typeLabel .. ")", "success")
  end

  return { tick = inv_tick }
end)()

local function update()

  -- приём команд по UDP (не блокирует)
  pcall(udpPoll)
  if (Time.time - (UDP_LOG_AT or 0)) > 5 then
    UDP_LOG_AT = Time.time
    log('UPD udp: fd=' .. tostring(UDP_STATE and UDP_STATE.fd)
      .. ' dbg=' .. tostring(UDP_DBG))
  end

  -- VIP: переотправка последнего статуса (раз в 10 с)
  do
    if (Time.time - (VIP_SENT_AT or 0)) > 1 then
      VIP_SENT_AT = Time.time
      local _nk = 0
      for _ in pairs(TCP_LAST) do _nk = _nk + 1 end
      local _rdy = gameReady()
      log('TCP BEAT: keys=' .. tostring(_nk) .. ' ready=' .. tostring(_rdy)
        .. ' vipDone=' .. tostring(vipDone) .. ' buffsDone=' .. tostring(buffsDone))
      pcall(function()
        saveStatus('ready', _rdy, _rdy and 'игра готова' or 'игра загружается', _rdy and 'success' or 'running')
      end)
      local items = {}
      for key, v in pairs(TCP_LAST) do
        local txt = v.text or ""
        txt = txt:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n'):gsub('\r', '\\r'):gsub('\t', '\\t')
        items[#items + 1] = string.format(
          '{"key":"%s","ok":%s,"text":"%s","ts":%d,"state":"%s"}',
          key, v.ok and "true" or "false", txt, v.ts or os.time(),
          tostring(v.state or "success"))
      end
      local _now = Time.time
      if #items > 0 or (_now - (UDP_HELLO_AT or 0)) > 2 then
        UDP_HELLO_AT = _now
        local _uid = "unknown"
        pcall(function() _uid = currentPlayerId() or "unknown" end)
        pcall(udpSend, '{"uid":"' .. tostring(_uid) .. '","batch":['
          .. table.concat(items, ",") .. ']}')
      end
    end
  end


  -- ТЕСТ: сеть из мода
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/test_net"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD test_net")
      local okF, ffi = pcall(require, "ffi")
      log('NET ffi: ok=' .. tostring(okF) .. ' type=' .. type(ffi))
      if okF and ffi then
        local okC, errC = pcall(function()
          ffi.cdef[[
            int socket(int domain, int type, int protocol);
            int connect(int sockfd, const void *addr, unsigned int addrlen);
            int send(int sockfd, const void *buf, unsigned int len, int flags);
            int close(int fd);
            unsigned short htons(unsigned short hostshort);
            unsigned int inet_addr(const char *cp);
          ]]
          local SOCK_STREAM = 1
          local AF_INET = 2
          local sock = ffi.C.socket(AF_INET, SOCK_STREAM, 0)
          log('NET socket=' .. tostring(sock))
          if sock >= 0 then
            local addr = ffi.new("char[16]")
            ffi.copy(addr, "\2\0", 2)             -- sa_family = AF_INET
            ffi.cast("unsigned short*", addr + 2)[0] = ffi.C.htons(8765)
            ffi.cast("unsigned int*", addr + 4)[0] = ffi.C.inet_addr("10.0.2.2")
            local rc = ffi.C.connect(sock, addr, 16)
            log('NET connect rc=' .. tostring(rc))
            ffi.C.close(sock)
          end
        end)
        log('NET test: ok=' .. tostring(okC) .. ' err=' .. tostring(errC))
      end
      local okS, sock2 = pcall(require, "socket")
      log('NET luasocket: ok=' .. tostring(okS))
    end
  end


  if not updateSeenAt or Time.time - updateSeenAt > 10 then
    updateSeenAt = Time.time
    log('tick alive ' .. tostring(math.floor(Time.time)))
  end
  -- таймаут ожидания ответа на поиск цели
  if findPending and findPending.at and (Time.time - findPending.at) > 20 then
    local kind = findPending.kind or 'criminal'
    findPending = nil
    log('FIND timeout (' .. tostring(kind) .. ')')
    if kind == 'gather' then
      saveStatus('mining', false, T('status.mining.timeout'), 'error')
    else
      saveStatus('criminal', false, T('status.criminal.timeout'), 'error')
    end
  end



















  -- ERRQ2
  do
    local cf = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/errq2", "rb")
    if cf then
      cf:close()
      pcall(function() os.remove("/sdcard/Android/data/com.yottagames.hdfy/files/errq2") end)
      pcall(function()
        local M = require("data.tables.error_code")
        local rows = M and M.rows or {}
        local nz, total = 0, 0
        local tr = _G.__ or _G._
        for _, row in ipairs(rows) do
          total = total + 1
          if type(row) == "table" and tonumber(row[2] or 0) ~= 0 then
            nz = nz + 1
            if nz <= 10 then
              local code = row[1]
              local key = row[2]
              local txt = nil
              if type(tr) == "function" then
                pcall(function() txt = tr("tips_" .. tostring(key)) end)
              end
              local td = nil
              pcall(function()
                local ET = require("app.common.tables.ErrorCodeTable").new()
                td = ET:tipDesc(tonumber(code))
              end)
              local t1, t2, t3 = nil, nil, nil
              if type(tr) == "function" then
                pcall(function() t1 = tr("error_" .. tostring(code)) end)
                pcall(function() t2 = tr("tips_" .. tostring(10000 + tonumber(key or 0))) end)
                pcall(function() t3 = tr("tips_" .. tostring(code)) end)
              end
              log("ERRQ2 code=" .. tostring(code) .. " key=" .. tostring(key)
                  .. " e=" .. tostring(t1) .. " t2=" .. tostring(t2)
                  .. " t3=" .. tostring(t3) .. " tipDesc=" .. tostring(td))
            end
          end
        end
        log("ERRQ2 total=" .. total .. " nonzero=" .. nz)
      end)
    end
  end

  -- ERRQ
  do
    local cf = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/errq", "rb")
    if cf then
      cf:close()
      pcall(function() os.remove("/sdcard/Android/data/com.yottagames.hdfy/files/errq") end)
      pcall(function()
        for _, nm in ipairs({ "data.tables.tips", "data.tables.error_code" }) do
          local M = require(nm)
          local rows = type(M) == "table" and (M.rows or M) or nil
          log("ERRQ " .. nm .. " rows=" .. type(rows))
          if type(rows) == "table" then
            local c = 0
            for k, v in pairs(rows) do
              c = c + 1
              if c <= 8 then
                local p2 = {}
                if type(v) == "table" then
                  for kk, vv in pairs(v) do table.insert(p2, tostring(kk) .. "=" .. tostring(vv)) end
                else
                  table.insert(p2, tostring(v))
                end
                log("ERRQ " .. nm .. " [" .. tostring(k) .. "] " .. table.concat(p2, " , "))
              end
            end
          end
        end
        local tr = _G.__ or _G._
        if type(tr) == "function" then
          local keys = {}
          for _, pref in ipairs({ "error_", "errorcode_", "err_", "error_msg_",
                                  "error_tips_", "tips_", "tip_", "code_", "e_", "msg_" }) do
            table.insert(keys, pref .. "3003")
            table.insert(keys, pref .. "3001")
          end
          table.insert(keys, "tips_10002")
          for _, k in ipairs(keys) do
            local ok, v = pcall(function() return tr(k) end)
            log("ERRQ TR " .. k .. " ok=" .. tostring(ok) .. " = " .. tostring(v))
          end
        end
      end)
    end
  end

  -- TS
  do
    local cf = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/ts", "rb")
    if cf then
      cf:close()
      pcall(function() os.remove("/sdcard/Android/data/com.yottagames.hdfy/files/ts") end)
      pcall(function()
        for _, bid in ipairs({ 16, 17, 18, 19 }) do
          local st = getTrainState(bid)
          if st then
            log("TS " .. barrackName(bid) .. ": num=" .. tostring(st.num)
                .. " end=" .. tostring(st.endTime) .. " army=" .. tostring(st.armyID))
          else
            log("TS " .. barrackName(bid) .. ": nil")
          end
        end
      end)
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





  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_train_window"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD dump_train_window")
      pcall(dumpTrainWindow)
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
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_gems"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD dump_gems")
      pcall(function()
        local itemConf = xyd.tables.item
        local ids = itemConf:getItemsByTypes(xyd.ItemType.MATERIAL) or {}
        local parts = {}
        for _, id in ipairs(ids) do
          local nm, color, para1 = "", 0, 0
          pcall(function() nm = __(itemConf:getName(id)) end)
          pcall(function() color = tonumber(itemConf:getColor(id)) or 0 end)
          pcall(function() para1 = tonumber(itemConf:getPara1(id)) or 0 end)
          nm = tostring(nm or ""):gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', ' ')
          table.insert(parts, string.format('{"id":%d,"para1":%s,"color":%d,"name":"%s"}',
            id, tostring(para1), color, nm))
        end
        local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/gems_list.json", "wb")
        if f then f:write("[" .. table.concat(parts, ",") .. "]"); f:close() end
        log("GEMS DUMP: " .. tostring(#parts))
      end)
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
      pcall(function() doGatherRes(tp, lv) end)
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
  -- RUN LUA FILE (temporary code execution command)
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/run_lua"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD run_lua")
      local tf = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/task.lua", "rb")
      if not tf then
        log("run_lua: task.lua not found")
      else
        local ts = tf:read("*a")
        tf:close()
        local fn, err = loadstring(ts, "@task.lua")
        if not fn then
          log("run_lua compile error: " .. tostring(err))
        else
          local ok, e = pcall(fn)
          if ok then log("run_lua OK") else log("run_lua runtime error: " .. tostring(e)) end
        end
      end
    end
  end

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
        saveStatus('criminal', true,
          'возврат ' .. fmtTime(remain2) .. ' (> 3 мин)', 'success')
        log('CRIMINAL: stop, march return ' .. tostring(math.floor(remain2)) .. 's')
        criminalSentCount = 0
        criminalCycle = false
        markCriminalTemporaryDone()
      else
        saveStatus('criminal', false, 'нет доступных линий (марш не создан)', 'error')
        log('CRIMINAL: stop, march not created (no free lines)')
        criminalCycle = false
        markCriminalTemporaryDone()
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
        pcall(function()
          if MOD_BUILDING_AUTO and MOD_BUILDING_AUTO.off then MOD_BUILDING_AUTO.off() end
        end)
        pcall(function() if STREETKING_RESET then STREETKING_RESET() end end)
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
      if st and st.lang then LANG = tostring(st.lang) end
      local okP, errP = pcall(doPlantationTick, st)
      if not okP then log('PLANT ERR: ' .. tostring(errP)) end
      local resOn = (st and st.resources == true) and true or false
      local newAuto = (botOn and resOn) and true or false
      -- ????? ???????? ????????? -> ????? ??????
      if st and (st.criminal_level ~= criminalLevelPrev or st.criminal_mode ~= criminalModePrev) then
        criminalLevelPrev = st and st.criminal_level
        criminalModePrev = st and st.criminal_mode
        CRIMINAL_REARM.pending = false
        CRIMINAL_REARM.free = nil
        criminalDone = false
        FORMATION_EMPTY = {}
        pcall(function() if STREETKING_RESET then STREETKING_RESET() end end)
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
        -- тренировка войск
        pcall(doTrainTick, st)
        -- автостройка зданий
        pcall(MOD_BUILDING_AUTO.tick, st)
        -- инвестиции (исследования Центра инвестиций)
        pcall(MOD_INVEST_AUTO.tick, st)
        -- усиления производства
        local okB, errB = pcall(doBuffsTick, st)
        if not okB then log('BUFFS ERR: ' .. tostring(errB)) end
        -- бонус базы: щит и скорость грабежа
        local okCB, errCB = pcall(doCityBuffTick, st)
        if not okCB then log('CITYBUFF ERR: ' .. tostring(errCB)) end
        -- производство самоцветов
        local okG, errG = pcall(doGemsTick, st)
        if not okG then log('GEMS ERR: ' .. tostring(errG)) end
        -- активные навыки Лидера
        local okAS, errAS = pcall(doActiveSkillsTick, st)
        if not okAS then log('ACTSK ERR: ' .. tostring(errAS)) end
        -- VIP
        local okV, errV = pcall(doVipTick, st)
        if not okV then log('VIP ERR: ' .. tostring(errV)) end
        -- клан: инвестиции
        pcall(doClanTick, st)
        -- клан: совместные задания
        pcall(doClanAssistTick, st)
        -- клан: помощь клану
        pcall(doClanHelpTick, st)
        -- клан: подарки клана (склад альянса)
        pcall(doClanGiftsTick, st)
      pcall(doIslandLikeTick, st)
      pcall(doStreetFightTick, st)
      pcall(doLighthouseTick, st)
        pcall(doDailyRewardsTick, st)
        pcall(doTimingRewardTick, st)
        pcall(doBlackMarketTick, st)
        pcall(doSignTick, st)
        pcall(doPrisonTick, st)
        -- добыча ресурсов из настроек морды (карточка «Добыча ресурсов»)
        if st and (st.mining ~= miningPrevOn or st.mining_type ~= miningPrevType
                   or st.mining_level ~= miningPrevLevel) then
          miningPrevOn = st and st.mining
          miningPrevType = st and st.mining_type
          miningPrevLevel = st and st.mining_level
          miningSentCount = 0
          MINING_SENT = {}
          miningBlocked = false
          GATHER_LEVEL = nil
          gatherSentPts = {}
          log('MINING: settings changed, reset')
        end

        local _gathUid = nil
        pcall(function() _gathUid = tostring(playerModel():getPlayerID() or "") end)
        if _gathUid ~= "" and _gathUid ~= gatherSentUid then
          gatherSentUid = _gathUid
          gatherSentPts = {}
          log('GATHER: new account, sent-points reset')
        end
        pcall(doGatherReturnTick, st)
  if Time.time - (CARMOD_CALL_DBG or 0) > 30 then CARMOD_CALL_DBG = Time.time; log('CARMOD_CALL st=' .. tostring(st and st.carmod_lottery) .. ' type=' .. tostring(type(doCarmodLotteryTick))) end
  pcall(doCarmodLotteryTick, st)
if miningBlocked and st and st.mining == true and gameReady() then
  local _fl = 0
  pcall(function() _fl = freeMarchLines() end)
  if _fl and _fl > 0 then
    miningBlocked = false
    miningSentCount = 0
    log('MINING: free lines (' .. tostring(_fl) .. ') -> unblock')
  end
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
            stopMining('нет свободных линий марша', false)
          else
            local tp = tonumber(st.mining_type) or 3
            local lv = tonumber(st.mining_level) or 6
            if GATHER_LEVEL then lv = GATHER_LEVEL end
            log('GATHER: cycle type=' .. tostring(tp) .. ' lv=' .. tostring(lv)
                .. ' freeLines=' .. tostring(freeLines) .. ' remain=' .. tostring(math.floor(remain)))
            pcall(function() doGatherRes(tp, lv) end)
          end
        end
      else
        CRIMINAL_REARM.pending = false
        CRIMINAL_REARM.free = nil
        criminalDone = false
      end
      if settingsState ~= newAuto then
        settingsState = newAuto
        autoOn = newAuto
        if autoOn then
          lastCollect = 0
          COLLECT_DONE = false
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
    if autoOn and not COLLECT_DONE and gameReady() then
      COLLECT_DONE = true
      doCollect('once')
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
-- Тик мода (обновление).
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

-- ===== Битва районов (StreetFightActivity): мониторинг + занятие/удержание =====
-- Временный код ставится через run_lua и при необходимости переносится в menu.lua.
pcall(function()
  local SF = {
    hooked = false,
    uid = nil,
    phase = nil,
    lastPhase = nil,
    phaseChangedAt = 0,

    infoPending = false,
    infoSentAt = 0,
    lastInfoReq = 0,
    infoBackoffUntil = 0,
    lastInfoAt = 0,

    thePlan = nil,
    planIdx = 0,
    planNextAt = 0,
    nextPlanAt = 0,

    streetWait = nil,
    streetResp = nil,
    selfReq = nil,
    lastSelfReqAt = 0,
    selfReqBackoffUntil = 0,
    needSelfScan = false,

    challengePending = false,
    challengeSentAt = 0,
    challengeInfo = nil,
    challengeBackoffUntil = 0,
    lastChallenge = nil,
    lastChallengeAt = 0,

    planMode = "enter",
    currentDouble = nil,
    leavePending = false,
    leaveSentAt = 0,
    leaveBackoffUntil = 0,
    nextRelocateAt = 0,

    selfStreet = nil,
    selfPos = nil,
    selfAlli = 0,
    selfAlliAt = 0,
    selfPower = nil,
    selfPowerAt = 0,

    lastDistrict = nil,
    lastPos = nil,

    lastError = nil,
    lastErrorAt = 0,

    statusAt = 0,
    statusText = '',
    statusState = '',
    lastTickAt = 0,
    lastSelfScanAt = 0,
    lastLogAt = 0,
    lastTickErr = nil,
    auto = true,
    attackWeaker = true,

    badTargets = {},
    selfFormation = nil,   -- {heroes={}, helis={}, army={{id,num},...}}
    fileFormation = nil,
    fileFormationUid = nil,
  }
  STREET_FIGHT_AUTO = SF

  local FILES = "/sdcard/Android/data/com.yottagames.hdfy/files"
  local FORM_FILE = FILES .. "/street_fight_formation.txt"
  local TAG = "street_fight_mod"

  local INFO_INTERVAL = 12
  local INFO_TIMEOUT = 9
  local STREET_TIMEOUT = 7
  local PLAN_GAP = 1.2
  local PLAN_RETRY = 40
  local RELOCATE_INTERVAL = 30
  local CHALLENGE_TIMEOUT = 15
  local STATUS_INTERVAL = 15
  local SELF_SCAN_INTERVAL = 5
  local SELF_REQ_INTERVAL = 20
  local BAD_TARGET_TTL = 900

  local function w(s)
    local ok = pcall(function() log("SF: " .. tostring(s)) end)
    if not ok then print("[SF] " .. tostring(s)) end
  end
  local function now() return Time.time end
  local function stnum(v)
    local n = tonumber(v)
    if n == nil then return nil end
    return n
  end
  local function sameId(a, b)
    if a == nil or b == nil then return false end
    return tostring(a) == tostring(b)
  end
  local function getModel()
    local m = nil
    pcall(function() m = xyd.ModelManager.get():loadModel(xyd.ModelType.STREET_FIGHT) end)
    return m
  end
  local function getPidStr()
    local p = nil
    pcall(function() p = xyd.Global and xyd.Global.playerID end)
    return tostring(p or "")
  end
  local function getSelfAlliID()
    local v = 0
    pcall(function()
      local am = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_ALLIANCE)
      if am then v = tonumber(am:getAiID()) or 0 end
    end)
    return v
  end
  local function isHeliId(hid)
    local v = false
    pcall(function() v = xyd.checkIfHelicopter(hid) == true end)
    return v
  end
  local function isCombatArmyId(id)
    local p4 = string.sub(tostring(id), 1, 4)
    return p4 == "1201" or p4 == "1202" or p4 == "1203" or p4 == "1204"
        or p4 == "1211" or p4 == "1212"
  end
  local function getMarchLimit()
    local n = nil
    pcall(function() n = tonumber(xyd.getMarchSoldierNumLimit()) end)
    if not n or n <= 0 then n = 200000 end
    return n
  end
  local function getAvailableArmy()
    local free = {}
    local am = nil
    pcall(function() am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY) end)
    if am then
      pcall(function()
        for id, ai in pairs(am:getAllArmyInfos()) do
          local n = 0
          pcall(function() n = tonumber(ai:getNumber()) or 0 end)
          if n > 0 then free[tostring(id)] = n end
        end
      end)
    end
    return free
  end
  local function clampArmy(list, free)
    local out, total = {}, 0
    local limit = getMarchLimit()
    for _, it in ipairs(list or {}) do
      local id = stnum(it.id or it.armyID or it.army_id or it.table_id)
      local num = stnum(it.num or it.armyNum or it.army_num or it.count)
      if id and num and num > 0 then
        local avail = free[tostring(id)] or 0
        local take = math.min(num, avail, limit - total)
        if take > 0 then
          out[#out + 1] = { id = id, num = take }
          total = total + take
        end
        if total >= limit then break end
      end
    end
    return out
  end
  local function armySignature(heroes, helis, army)
    local parts = {}
    for _, h in ipairs(heroes or {}) do parts[#parts + 1] = "H" .. tostring(h) end
    for _, h in ipairs(helis or {}) do parts[#parts + 1] = "C" .. tostring(h) end
    for _, a in ipairs(army or {}) do parts[#parts + 1] = "A" .. tostring(a.id) .. "x" .. tostring(a.num) end
    return table.concat(parts, ",")
  end
  local function saveFormationFile(heroes, helis, army, uid)
    local ok, err = pcall(function()
      local f = io.open(FORM_FILE, "w")
      if not f then error("open failed") end
      f:write("PID " .. tostring(uid or getPidStr()) .. "\n")
      if heroes and #heroes > 0 then
        local p = {}
        for _, h in ipairs(heroes) do p[#p + 1] = tostring(h) end
        f:write("HERO " .. table.concat(p, " ") .. "\n")
      end
      if helis and #helis > 0 then
        local p = {}
        for _, h in ipairs(helis) do p[#p + 1] = tostring(h) end
        f:write("HELI " .. table.concat(p, " ") .. "\n")
      end
      for _, a in ipairs(army or {}) do
        f:write("ARMY " .. tostring(a.id) .. " " .. tostring(a.num) .. "\n")
      end
      f:close()
    end)
    if not ok then w("save formation file error " .. tostring(err)) end
  end
  local function loadFormationFile(uid)
    SF.fileFormation = nil
    SF.fileFormationUid = nil
    local ok, err = pcall(function()
      local f = io.open(FORM_FILE, "r")
      if not f then return end
      local heroes, helis, army = {}, {}, {}
      local filePid = nil
      for line in f:lines() do
        local tag, rest = line:match("^(%u+)%s*(.*)$")
        if tag == "PID" then
          filePid = rest:match("%S+")
        elseif tag == "HERO" then
          for id in rest:gmatch("%S+") do heroes[#heroes + 1] = tonumber(id) or id end
        elseif tag == "HELI" then
          for id in rest:gmatch("%S+") do helis[#helis + 1] = tonumber(id) or id end
        elseif tag == "ARMY" then
          local id, num = rest:match("(%S+)%s+(%S+)")
          id, num = tonumber(id), tonumber(num)
          if id and num and num > 0 then army[#army + 1] = { id = id, num = num } end
        end
      end
      f:close()
      if filePid and uid and tostring(filePid) ~= tostring(uid) then
        return
      end
      if #army > 0 then
        SF.fileFormation = { heroes = heroes, helis = helis, army = army }
        SF.fileFormationUid = tostring(uid or "")
      end
    end)
    if not ok then w("load formation file error " .. tostring(err)) end
  end
  local function storeFormation(heroes, helis, army)
    if not army or #army == 0 then return end
    local sig = armySignature(heroes, helis, army)
    if SF.selfFormation and SF.selfFormation.sig == sig then return end
    SF.selfFormation = { heroes = heroes or {}, helis = helis or {}, army = army, sig = sig }
    saveFormationFile(heroes, helis, army, SF.uid)
  end
  local function extractSelfFormation(model)
    local sid = SF.selfStreet
    if not sid or sid < 1 or sid > 9 then return end
    local list = nil
    pcall(function() list = model:getStreetInfoByIdx(sid) end)
    if not list then return end
    local me = getPidStr()
    local cap = 0
    pcall(function() cap = tonumber(list:getCapacity()) or 0 end)
    local myPos = SF.selfPos
    local myInfo = nil
    if myPos then
      pcall(function() myInfo = list:getPlayerInfoByPos(myPos) end)
    end
    if not myInfo or myInfo:isEmpty() or not sameId(myInfo:getPlayerID(), me) then
      myInfo, myPos = nil, nil
      for pos = 1, cap do
        local info = nil
        pcall(function() info = list:getPlayerInfoByPos(pos) end)
        if info and not info:isEmpty() and sameId(info:getPlayerID(), me) then
          myInfo, myPos = info, pos
          break
        end
      end
    end
    if not myInfo then return end
    SF.selfPos = myPos
    local power = nil
    pcall(function() power = tonumber(myInfo:getPower()) end)
    if power then SF.selfPower = power; SF.selfPowerAt = now() end

    local key = me .. "_" .. tostring(sid) .. "_" .. tostring(myPos)
    local detail = nil
    pcall(function() detail = model:getFormationSaveData(key) end)
    if type(detail) ~= "table" then
      local fd = model.formationDatas_
      if type(fd) == "table" then detail = fd[key] end
    end
    if type(detail) ~= "table" then return end

    local army = {}
    for _, ai in ipairs(detail.armyList or {}) do
      local id = tonumber(ai.armyID or ai.army_id or ai.id or ai.table_id)
      local num = tonumber(ai.armyNum or ai.army_num or ai.num or ai.count)
      if id and num and num > 0 then army[#army + 1] = { id = id, num = num } end
    end
    local heroes, helis = {}, {}
    for _, hi in ipairs(detail.heroInfo or {}) do
      local hid = nil
      if type(hi) == "table" then
        if hi.hero_id then hid = hi.hero_id
        elseif hi.heroID then hid = hi.heroID
        elseif hi.heroId then hid = hi.heroId
        elseif type(hi._fields) == "table" then
          for fdesc, v in pairs(hi._fields) do
            local nm = type(fdesc) == "table" and fdesc.name or tostring(fdesc)
            if nm == "hero_id" or nm == "id" or nm == "heroId" then hid = v; break end
          end
        end
      end
      hid = tonumber(hid)
      if hid then
        if isHeliId(hid) then helis[#helis + 1] = hid
        else heroes[#heroes + 1] = hid end
      end
    end
    for _, hi in ipairs(detail.helicopterInfo or {}) do
      local hid = nil
      if type(hi) == "table" then
        if hi.helicopter_id then hid = hi.helicopter_id
        elseif hi.heli_id then hid = hi.heli_id
        elseif hi.hero_id then hid = hi.hero_id
        elseif hi.id then hid = hi.id
        elseif type(hi._fields) == "table" then
          for fdesc, v in pairs(hi._fields) do
            local nm = type(fdesc) == "table" and fdesc.name or tostring(fdesc)
            if nm == "helicopter_id" or nm == "heli_id" or nm == "hero_id" or nm == "id" then hid = v; break end
          end
        end
      end
      hid = tonumber(hid)
      if hid then helis[#helis + 1] = hid end
    end
    if #army > 0 then
      storeFormation(heroes, helis, army)
    end
  end
  local function defaultHeroIDsFromModel()
    local ids = {}
    pcall(function()
      local hm = xyd.ModelManager.get():loadModel(xyd.ModelType.HERO)
      if not hm then return end
      local maxNum = nil
      pcall(function() maxNum = xyd.getHeroAndSeasonHeroMaxMarchNum(xyd.getHeroMaxMarchNum(), nil) end)
      local r = { hm:getCanUseHeroIDsByMarchType(nil, nil, nil, maxNum) }
      if r and r[1] and #r[1] > 0 then ids = r[1] end
    end)
    return ids
  end
  local function getArmyFromFormationOne(free)
    local fm = nil
    pcall(function() fm = xyd.ModelManager.get():loadModel(xyd.ModelType.FORMATION) end)
    local list = {}
    if fm then
      pcall(function()
        local info = fm:getInfoByID(1)
        if not info then return end
        for aid, ai in pairs(info:getArmyList()) do
          local cat = 0
          pcall(function() cat = tonumber(xyd.tables.army:getCategory(aid)) end)
          local need = 0
          pcall(function() need = tonumber(ai:getNumber()) or 0 end)
          if need > 0 and cat ~= 205 and isCombatArmyId(aid) then
            list[#list + 1] = { id = tonumber(aid), num = need }
          end
        end
      end)
    end
    if #list == 0 then
      local am = nil
      pcall(function() am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY) end)
      if am then
        local types = 0
        pcall(function()
          for id, ai in pairs(am:getAllArmyInfos()) do
            if types < 8 then
              local cat = 0
              pcall(function() cat = tonumber(xyd.tables.army:getCategory(id)) end)
              local n = 0
              pcall(function() n = tonumber(ai:getNumber()) or 0 end)
              if n > 0 and cat ~= 205 and isCombatArmyId(id) then
                list[#list + 1] = { id = tonumber(id), num = n }
                types = types + 1
              end
            end
          end
        end)
      end
    end
    return clampArmy(list, free)
  end
  local function getChallengeFormation()
    local model = getModel()
    local free = getAvailableArmy()
    local heroes, helis, army = nil, nil, nil
    local savedArmy = nil
    if model then pcall(function() savedArmy = model:getLastMarchInfo() end) end
    if type(savedArmy) == "table" and #savedArmy > 0 then
      army = clampArmy(savedArmy, free)
      if army and #army > 0 then
        local savedHeroes = nil
        pcall(function() savedHeroes = model:getLastHeroIDs() end)
        heroes, helis = {}, {}
        for _, hid in ipairs(savedHeroes or {}) do
          hid = tonumber(hid)
          if hid then
            if isHeliId(hid) then helis[#helis + 1] = hid
            else heroes[#heroes + 1] = hid end
          end
        end
      else
        army = nil
      end
    end
    if not army and SF.selfFormation and #SF.selfFormation.army > 0 then
      army = clampArmy(SF.selfFormation.army, free)
      if army and #army > 0 then
        heroes, helis = {}, {}
        for _, hid in ipairs(SF.selfFormation.heroes or {}) do heroes[#heroes + 1] = hid end
        for _, hid in ipairs(SF.selfFormation.helis or {}) do helis[#helis + 1] = hid end
      else
        army = nil
      end
    end
    if not army then
      if SF.uid ~= SF.fileFormationUid then
        loadFormationFile(SF.uid)
      end
      if SF.fileFormation and #SF.fileFormation.army > 0 then
        army = clampArmy(SF.fileFormation.army, free)
        if army and #army > 0 then
          heroes, helis = {}, {}
          for _, hid in ipairs(SF.fileFormation.heroes or {}) do heroes[#heroes + 1] = hid end
          for _, hid in ipairs(SF.fileFormation.helis or {}) do helis[#helis + 1] = hid end
        else
          army = nil
        end
      end
    end
    if not army then
      army = getArmyFromFormationOne(free)
      heroes, helis = {}, {}
      for _, hid in ipairs(defaultHeroIDsFromModel()) do
        hid = tonumber(hid)
        if hid then
          if isHeliId(hid) then helis[#helis + 1] = hid
          else heroes[#heroes + 1] = hid end
        end
      end
    end
    return heroes or {}, helis or {}, army or {}
  end

  local function fmtLeft(sec)
    sec = tonumber(sec) or 0
    if sec < 0 then sec = 0 end
    local d = math.floor(sec / 86400)
    local h = math.floor((sec % 86400) / 3600)
    local m = math.floor((sec % 3600) / 60)
    if d > 0 then return string.format("%dд %02dч", d, h) end
    if h > 0 then return string.format("%dч %02dм", h, m) end
    return string.format("%dм", m)
  end
  local function phaseName(p)
    if p == 1 then return "не открыто" end
    if p == 2 then return "подготовка" end
    if p == 3 then return "битва" end
    if p == 4 then return "итоги" end
    if p == 5 then return "завершено" end
    return "фаза " .. tostring(p)
  end
  local function updateStatus(model, phase, t)
    if phase == nil then return end
    local parts = { "Битва районов" }
    local left = nil
    pcall(function() left = tonumber(model:getStageLeftTime()) end)
    local pn = phaseName(phase)
    if left and (phase == 2 or phase == 3 or phase == 4) then
      parts[#parts + 1] = pn .. " " .. fmtLeft(left)
    else
      parts[#parts + 1] = pn
    end
    if phase == 2 or phase == 3 or phase == 4 then
      local score = nil; local rank = nil; local arank = nil
      pcall(function() score = tonumber(model:getSelfScore()) end)
      pcall(function() rank = tonumber(model:getSelfRank()) end)
      pcall(function() arank = tonumber(model:getSelfAllianceRank()) end)
      if score then parts[#parts + 1] = "очки " .. tostring(score) end
      if rank and rank > 0 then parts[#parts + 1] = "место " .. tostring(rank) end
      if arank and arank > 0 then parts[#parts + 1] = "клан " .. tostring(arank) end
      local energy = nil; local emax = nil
      pcall(function() energy = tonumber(model:getSelfPower()) end)
      pcall(function() emax = tonumber(model:getPowerUpper()) end)
      if energy then parts[#parts + 1] = "энергия " .. tostring(energy) .. "/" .. tostring(emax or 10) end
      local sid = SF.selfStreet
      if not sid then pcall(function() sid = tonumber(model:getSelfStreetIdx()) end) end
      if sid and sid >= 1 and sid <= 9 then
        local ds = "район " .. tostring(sid)
        if SF.selfPos then ds = ds .. " (" .. tostring(SF.selfPos) .. ")" end
        local list = nil
        pcall(function() list = model:getStreetInfoByIdx(sid) end)
        if list then
          local dbl = false
          pcall(function() dbl = list:isDoubleStreet() == true end)
          if dbl then ds = ds .. " ×2" end
        end
        parts[#parts + 1] = ds
      elseif sid == 10 then
        parts[#parts + 1] = "старт"
      end
      if SF.selfPower then parts[#parts + 1] = "сила " .. tostring(SF.selfPower) end
    end
    local text = table.concat(parts, " · ")
    local state = (SF.challengePending or SF.leavePending) and "running" or "success"
    local changed = text ~= SF.statusText or state ~= (SF.statusState or "")
    if changed or t - (SF.statusAt or 0) >= STATUS_INTERVAL then
      saveStatus("street_fight", true, text, state)
      SF.statusText = text
      SF.statusState = state
      SF.statusAt = t
    end
  end

  local function addBadTarget(targetId, t)
    targetId = tonumber(targetId)
    if targetId and targetId > 0 then
      SF.badTargets[tostring(targetId)] = t + BAD_TARGET_TTL
    end
  end
  local function isBadTarget(targetId, t)
    local v = SF.badTargets[tostring(targetId or "")]
    return v ~= nil and t < v
  end

  local function onInfoEvent(e)
    local t = now()
    SF.infoPending = false
    SF.lastInfoAt = t
    local p = (e and e.params) or {}
    local sid = tonumber(p.street_id)
    local pos = tonumber(p.position)
    if t >= (SF.holdUntil or 0) then
      if sid and sid > 0 then SF.selfStreet = sid end
      if pos then SF.selfPos = pos end
      if SF.selfStreet and SF.selfStreet >= 1 and SF.selfStreet <= 9 then
        SF.lastDistrict = SF.selfStreet
        SF.lastPos = SF.selfPos
      end
    end
    SF.infoAt = t
  end
  local function onStreetEvent(e)
    local t = now()
    local p = (e and e.params) or {}
    local sid = tonumber(p.street_id)
    if not sid then return end
    if SF.streetWait and SF.streetWait.idx == sid then
      SF.streetResp = { idx = sid, at = t }
      SF.streetWait = nil
    elseif SF.selfReq and SF.selfReq.idx == sid then
      SF.selfReq = nil
    end
    if SF.selfStreet and sid == SF.selfStreet then
      SF.needSelfScan = true
    end
  end
  local function onChallengeEvent(e)
    local t = now()
    local p = (e and e.params) or {}
    local info = SF.challengeInfo or {}
    local sid = tonumber(p.street_id) or info.street
    local pos = tonumber(p.position) or info.pos
    local target = tonumber(p.to_player_id) or info.target or 0
    local result = tonumber(p.challenge_result)
    local wasLeave = SF.leavePending
    SF.leavePending = false
    SF.challengePending = false
    SF.challengeInfo = nil
    SF.lastChallengeAt = t
    SF.lastChallenge = { street = sid, pos = pos, target = target, result = result }
    if result == 1 then
      if sid and sid > 0 then SF.selfStreet = sid end
      if pos then SF.selfPos = pos end
      if sid and sid >= 1 and sid <= 9 then
        SF.lastDistrict = sid
        SF.lastPos = pos
        SF.holdUntil = t + 4
        w("challenge success street=" .. tostring(sid) .. " pos=" .. tostring(pos))
      else
        w("challenge success no district street=" .. tostring(sid))
      end
      SF.needSelfScan = true
      SF.selfPowerAt = 0
      SF.lastInfoReq = 0
    else
      addBadTarget(target, t)
      SF.challengeBackoffUntil = t + 20
      SF.nextPlanAt = math.max(SF.nextPlanAt or 0, t + 20)
      w("challenge fail street=" .. tostring(sid) .. " target=" .. tostring(target) .. " result=" .. tostring(result))
    end
    if wasLeave then
      SF.thePlan = nil
      SF.planIdx = 0
      SF.planMode = "enter"
      if result == 1 then
        SF.leaveBackoffUntil = 0
        SF.challengeBackoffUntil = 0
        SF.nextPlanAt = 0
        w("leave success")
      else
        SF.leaveBackoffUntil = t + 30
        SF.nextRelocateAt = t + RELOCATE_INTERVAL
        w("leave fail")
      end
    end
  end
  local function onErrorEvent(e)
    local t = now()
    local p = (e and e.params) or {}
    local mid = tonumber(p.err_mid)
    local code = tonumber(p.error_code)
    SF.lastError = { mid = mid, code = code, at = t }
    SF.lastErrorAt = t
    if mid == 9843 then
      SF.infoPending = false
      SF.infoBackoffUntil = t + 20
    elseif mid == 9844 then
      if SF.streetWait then
        SF.streetResp = { idx = SF.streetWait.idx, error = code, at = t }
        SF.streetWait = nil
      end
      if SF.selfReq then
        SF.selfReq = nil
        SF.selfReqBackoffUntil = t + 20
      end
    elseif mid == 9845 then
      if SF.leavePending then
        SF.leavePending = false
        SF.leaveBackoffUntil = t + 30
        SF.nextRelocateAt = t + RELOCATE_INTERVAL
        SF.thePlan = nil
        SF.planIdx = 0
        SF.planMode = "enter"
        SF.lastChallengeAt = t
        SF.lastChallenge = { result = -1, error = code, leave = true }
        w("leave error code=" .. tostring(code))
      elseif SF.challengePending then
        local target = (SF.challengeInfo and SF.challengeInfo.target) or 0
        addBadTarget(target, t)
        SF.challengePending = false
        SF.challengeInfo = nil
        SF.lastChallengeAt = t
        SF.lastChallenge = { result = -1, error = code }
        SF.challengeBackoffUntil = t + 20
        SF.nextPlanAt = math.max(SF.nextPlanAt or 0, t + 20)
      end
    end
    w("error mid=" .. tostring(mid) .. " code=" .. tostring(code))
  end
  local function hook()
    if SF.hooked then return end
    local ok = pcall(function()
      local D = xyd.EventDispatcher.inner()
      pcall(function() D:removeEventListenersByTag(TAG) end)
      local function add(ev, fn)
        if ev ~= nil then D:addEventListener(tostring(ev), fn, TAG) end
      end
      add(xyd.event.GET_STREET_FIGHT_ACTIVITY_INFO, onInfoEvent)
      add(xyd.event.GET_STREET_FIGHT_STREET_INFO, onStreetEvent)
      add(xyd.event.CHALLENGE_STREET_FIGHT_ENEMY, onChallengeEvent)
      add("61440", onErrorEvent)
    end)
    SF.hooked = ok
    if not ok then w("hook failed") end
  end
  local function requestInfo()
    local t = now()
    SF.infoPending = true
    SF.infoSentAt = t
    SF.lastInfoReq = t
    local ok = pcall(function()
      local msg = messages_pb.get_street_fight_activity_info_req()
      xyd.Backend.get():request(xyd.mid.GET_STREET_FIGHT_ACTIVITY_INFO, msg)
    end)
    if not ok then SF.infoPending = false; SF.infoBackoffUntil = t + 20 end
  end
  local function sendStreetInfo(streetID, forSelf)
    local t = now()
    if forSelf then
      SF.selfReq = { idx = streetID, at = t }
      SF.lastSelfReqAt = t
    else
      SF.streetWait = { idx = streetID, at = t }
    end
    local ok = pcall(function()
      local msg = messages_pb.get_street_fight_street_info_req()
      msg.street_id = streetID
      xyd.Backend.get():request(xyd.mid.GET_STREET_FIGHT_STREET_INFO, msg)
    end)
    if not ok then
      if forSelf then SF.selfReq = nil; SF.selfReqBackoffUntil = t + 20
      else SF.streetWait = nil; SF.streetResp = { idx = streetID, error = -1, at = t } end
      return false
    end
    return true
  end
  local function sendChallenge(streetID, pos, targetID)
    local t = now()
    local heroes, helis, army = getChallengeFormation()
    if not heroes then heroes = {} end
    if not helis then helis = {} end
    if not army or #army == 0 then
      w("challenge abort: no army")
      SF.challengeBackoffUntil = t + 30
      SF.nextPlanAt = math.max(SF.nextPlanAt or 0, t + 30)
      return false
    end
    local msg = messages_pb.challenge_street_fight_enemy_req()
    msg.street_id = streetID
    if pos then msg.position = pos end
    if targetID and targetID ~= 0 then msg.to_player_id = targetID end
    for _, hid in ipairs(heroes) do table.insert(msg.hero_list, hid) end
    for _, hid in ipairs(helis) do table.insert(msg.helicopter_list, hid) end
    for _, it in ipairs(army) do
      local a = messages_pb.street_army_list_info()
      a.army_id = it.id
      a.army_num = it.num
      table.insert(msg.army_list, a)
    end
    SF.challengePending = true
    SF.challengeSentAt = t
    SF.challengeInfo = { street = streetID, pos = pos, target = targetID or 0 }
    SF.challengeBackoffUntil = 0
    local ok = pcall(function()
      xyd.Backend.get():request(xyd.mid.CHALLENGE_STREET_FIGHT_ENEMY, msg)
    end)
    if not ok then
      SF.challengePending = false
      SF.challengeInfo = nil
      SF.challengeBackoffUntil = t + 20
      SF.nextPlanAt = math.max(SF.nextPlanAt or 0, t + 20)
      w("challenge send error")
      return false
    end
    saveFormationFile(heroes, helis, army, SF.uid)
    w("challenge send street=" .. tostring(streetID) .. " pos=" .. tostring(pos)
      .. " target=" .. tostring(targetID or 0) .. " heroes=" .. #heroes
      .. " helis=" .. #helis .. " army=" .. #army)
    return true
  end
  local function selfStreetDouble(model)
    local sid = SF.selfStreet
    if not sid or sid < 1 or sid > 9 then return nil end
    local list = nil
    pcall(function() list = model:getStreetInfoByIdx(sid) end)
    if not list then return nil end
    local dbl = nil
    pcall(function() dbl = list:isDoubleStreet() end)
    if dbl == nil then return nil end
    return dbl == true
  end
  local function sendLeave()
    local t = now()
    if SF.leavePending or SF.challengePending then return false end
    SF.leavePending = true
    SF.leaveSentAt = t
    SF.leaveBackoffUntil = 0
    local ok = pcall(function()
      local msg = messages_pb.challenge_street_fight_enemy_req()
      msg.street_id = 10
      msg.position = 0
      xyd.Backend.get():request(xyd.mid.CHALLENGE_STREET_FIGHT_ENEMY, msg)
    end)
    if not ok then
      SF.leavePending = false
      SF.leaveBackoffUntil = t + 30
      SF.nextRelocateAt = t + RELOCATE_INTERVAL
      w("leave send error")
      return false
    end
    w("leave send for relocate")
    return true
  end
  local function planScore(model, id)
    local level, dbl = 0, false
    local list = nil
    pcall(function() list = model:getStreetInfoByIdx(id) end)
    if list then
      pcall(function() level = tonumber(list:getLevel()) or 0 end)
      pcall(function() dbl = list:isDoubleStreet() == true end)
    end
    local selfRate = 0
    pcall(function() selfRate = tonumber(model:getProductionSpeedByStreetLevel(level)) or 0 end)
    -- Все районы ×2 всегда выше любых районов без ×2.
    -- Внутри одной группы сохраняем приоритет последнего района и силу производства.
    local lastBonus = (id == SF.lastDistrict) and 50000 or 0
    return (dbl and 1000000 or 0) + lastBonus + selfRate * (dbl and 2 or 1) * 1000 + level * 10
  end
  local function buildPlan(model)
    local arr = {}
    for i = 1, 9 do arr[#arr + 1] = i end
    table.sort(arr, function(a, b)
      local sa, sb = planScore(model, a), planScore(model, b)
      if sa == sb then return a < b end
      return sa > sb
    end)
    SF.thePlan = arr
    SF.planMode = "enter"
    SF.planIdx = 1
    SF.planNextAt = now() + PLAN_GAP
    w("plan " .. table.concat(arr, ","))
  end
  local function buildRelocatePlan(model)
    local arr = {}
    for i = 1, 9 do
      if i ~= SF.selfStreet then
        local list = nil
        pcall(function() list = model:getStreetInfoByIdx(i) end)
        if list then
          local dbl = false
          pcall(function() dbl = list:isDoubleStreet() == true end)
          if dbl then arr[#arr + 1] = i end
        end
      end
    end
    if #arr == 0 then
      SF.thePlan = nil
      SF.nextRelocateAt = now() + RELOCATE_INTERVAL
      return false
    end
    table.sort(arr, function(a, b)
      local sa, sb = planScore(model, a), planScore(model, b)
      if sa == sb then return a < b end
      return sa > sb
    end)
    SF.thePlan = arr
    SF.planMode = "relocate"
    SF.planIdx = 1
    SF.planNextAt = now() + PLAN_GAP
    w("relocate plan " .. table.concat(arr, ","))
    return true
  end
  local function processStreetResp(model)
    local resp = SF.streetResp
    if not resp then return end
    SF.streetResp = nil
    local t = now()
    if resp.error then
      w("street info error idx=" .. tostring(resp.idx) .. " code=" .. tostring(resp.error))
      if SF.thePlan then
        SF.planIdx = SF.planIdx + 1
        SF.planNextAt = t + PLAN_GAP
        if SF.planIdx > #SF.thePlan then
          SF.thePlan = nil
          if SF.planMode == "relocate" then
            SF.nextRelocateAt = t + RELOCATE_INTERVAL
          else
            SF.nextPlanAt = t + PLAN_RETRY
          end
        end
      end
      return
    end
    if not SF.thePlan or SF.phase ~= 3 then return end
    if not SF.auto then SF.thePlan = nil; return end
    local inNow = SF.selfStreet and SF.selfStreet >= 1 and SF.selfStreet <= 9
    local relocating = (SF.planMode == "relocate")
    if inNow then
      local dbl = selfStreetDouble(model)
      if not relocating or dbl ~= false then
        SF.thePlan = nil
        return
      end
    end
    local list = nil
    pcall(function() list = model:getStreetInfoByIdx(resp.idx) end)
    if not list then
      SF.planIdx = SF.planIdx + 1
      SF.planNextAt = t + PLAN_GAP
      return
    end
    if relocating then
      local still = false
      pcall(function() still = list:isDoubleStreet() == true end)
      if not still then
        SF.planIdx = SF.planIdx + 1
        SF.planNextAt = t + PLAN_GAP
        if SF.planIdx > #SF.thePlan then
          SF.thePlan = nil
          SF.nextRelocateAt = t + RELOCATE_INTERVAL
        end
        return
      end
    end
    local cap = 0
    pcall(function() cap = tonumber(list:getCapacity()) or 0 end)
    local freePos = nil
    local targetId, targetPos, targetPower = nil, nil, nil
    if cap > 0 then
      for pos = 1, cap do
        local info = nil
        pcall(function() info = list:getPlayerInfoByPos(pos) end)
        if info then
          local empty = false
          pcall(function() empty = info:isEmpty() == true end)
          if empty then
            if not freePos then freePos = pos end
          elseif SF.selfPower and SF.selfPower > 0 then
            local can, isSelf, power, alli, pid = false, false, nil, nil, nil
            pcall(function() can = info:checkCanChallenge() == true end)
            pcall(function() isSelf = info:isSelf() == true end)
            pcall(function() power = tonumber(info:getPower()) end)
            pcall(function() alli = tonumber(info:getAlliID()) end)
            pcall(function() pid = tonumber(info:getPlayerID()) end)
            local notClan = true
            if SF.selfAlli and SF.selfAlli > 0 and alli and alli == SF.selfAlli then notClan = false end
            if SF.attackWeaker and not isSelf and can and notClan and pid and power and power < SF.selfPower
               and not isBadTarget(pid, t) then
              if not targetPower or power < targetPower then
                targetId, targetPos, targetPower = pid, pos, power
              end
            end
          end
        end
      end
    end
    local sid = resp.idx
    if freePos then
      SF.thePlan = nil
      if relocating then
        SF.planMode = "enter"
        w("relocate candidate free pos " .. tostring(freePos) .. " in street " .. tostring(sid))
        sendLeave()
        return
      end
      w("free pos " .. tostring(freePos) .. " in street " .. tostring(sid))
      sendChallenge(sid, freePos, nil)
      return
    end
    if targetId and targetPos then
      SF.thePlan = nil
      if relocating then
        SF.planMode = "enter"
        w("relocate candidate target " .. tostring(targetId) .. " street " .. tostring(sid)
          .. " pos " .. tostring(targetPos) .. " power " .. tostring(targetPower))
        sendLeave()
        return
      end
      w("attack target " .. tostring(targetId) .. " street " .. tostring(sid)
        .. " pos " .. tostring(targetPos) .. " power " .. tostring(targetPower)
        .. " my " .. tostring(SF.selfPower))
      sendChallenge(sid, targetPos, targetId)
      return
    end
    SF.planIdx = SF.planIdx + 1
    SF.planNextAt = t + PLAN_GAP
    if SF.planIdx > #SF.thePlan then
      SF.thePlan = nil
      if SF.planMode == "relocate" then
        SF.nextRelocateAt = t + RELOCATE_INTERVAL
      else
        SF.nextPlanAt = t + PLAN_RETRY
      end
      w("no targets, retry later")
    end
  end
  local function scanSelf(model)
    local sid = SF.selfStreet
    if not sid or sid < 1 or sid > 9 then return end
    local list = nil
    pcall(function() list = model:getStreetInfoByIdx(sid) end)
    if not list then return end
    local me = getPidStr()
    local cap = 0
    pcall(function() cap = tonumber(list:getCapacity()) or 0 end)
    for pos = 1, cap do
      local info = nil
      pcall(function() info = list:getPlayerInfoByPos(pos) end)
      if info and not info:isEmpty() and sameId(info:getPlayerID(), me) then
        SF.selfPos = pos
        local p = nil
        pcall(function() p = tonumber(info:getPower()) end)
        if p then SF.selfPower = p; SF.selfPowerAt = now() end
        break
      end
    end
    extractSelfFormation(model)
  end
  local function tick(st)
    if not st or st.street_fight ~= true then return end
    if st.temporary_events == false then return end
    SF.auto = st.street_fight_auto ~= false
    SF.attackWeaker = st.street_fight_attack_weaker ~= false
    if not xyd or not xyd.Backend or not xyd.ModelManager then return end
    local t = now()
    if SF.lastTickAt and t - SF.lastTickAt < 1 then return end
    SF.lastTickAt = t
    if not gameReady() then return end
    local model = getModel()
    if not model then return end
    local uid = getPidStr()
    if uid == "" then return end
    if SF.uid ~= uid then
      SF.uid = uid
      SF.selfStreet = nil
      SF.selfPos = nil
      SF.selfPower = nil
      SF.selfPowerAt = 0
      SF.lastDistrict = nil
      SF.lastPos = nil
      SF.thePlan = nil
      SF.planIdx = 0
      SF.streetWait = nil
      SF.streetResp = nil
      SF.selfReq = nil
      SF.challengePending = false
      SF.challengeInfo = nil
      SF.leavePending = false
      SF.leaveSentAt = 0
      SF.leaveBackoffUntil = 0
      SF.nextRelocateAt = 0
      SF.planMode = "enter"
      SF.currentDouble = nil
      SF.lastChallenge = nil
      SF.lastChallengeAt = 0
      SF.statusText = ""
      SF.statusState = ""
      SF.lastPhase = nil
      SF.selfFormation = nil
      SF.fileFormation = nil
      SF.fileFormationUid = nil
      SF.badTargets = {}
      SF.selfAlli = getSelfAlliID()
      SF.selfAlliAt = t
      loadFormationFile(uid)
    end
    hook()
    if t - (SF.selfAlliAt or 0) > 300 then
      SF.selfAlli = getSelfAlliID()
      SF.selfAlliAt = t
    end
    local phase = nil
    pcall(function() phase = tonumber(model:getActStatus()) end)
    if phase == nil then return end
    SF.phase = phase
    if SF.lastPhase ~= phase then
      SF.lastPhase = phase
      SF.phaseChangedAt = t
      SF.lastInfoReq = 0
      SF.thePlan = nil
      SF.planIdx = 0
      if phase == 2 then
        SF.lastDistrict = nil
        SF.lastPos = nil
      end
    end
    if not SF.selfStreet then
      local s = nil
      pcall(function() s = tonumber(model:getSelfStreetIdx()) end)
      if s and s > 0 then SF.selfStreet = s end
    end
    if phase == 2 or phase == 3 or phase == 4 then
      if not SF.infoPending and t - (SF.lastInfoReq or 0) >= INFO_INTERVAL and t >= (SF.infoBackoffUntil or 0) then
        requestInfo()
      end
      if SF.infoPending and t - (SF.infoSentAt or 0) > INFO_TIMEOUT then
        SF.infoPending = false
        SF.infoBackoffUntil = t + 20
        w("info timeout")
      end
    end
    if SF.streetWait and t - SF.streetWait.at > STREET_TIMEOUT then
      SF.streetResp = { idx = SF.streetWait.idx, error = "timeout", at = t }
      SF.streetWait = nil
    end
    if SF.streetResp then processStreetResp(model) end
    if SF.selfReq and t - SF.selfReq.at > STREET_TIMEOUT then
      SF.selfReq = nil
      SF.selfReqBackoffUntil = t + 20
      w("self street timeout")
    end
    if SF.challengePending and t - (SF.challengeSentAt or 0) > CHALLENGE_TIMEOUT then
      local target = (SF.challengeInfo and SF.challengeInfo.target) or 0
      addBadTarget(target, t)
      SF.challengePending = false
      SF.challengeInfo = nil
      SF.challengeBackoffUntil = t + 20
      SF.nextPlanAt = math.max(SF.nextPlanAt or 0, t + 20)
      w("challenge timeout")
    end
    if SF.leavePending and t - (SF.leaveSentAt or 0) > CHALLENGE_TIMEOUT then
      SF.leavePending = false
      SF.leaveBackoffUntil = t + 30
      SF.nextRelocateAt = t + RELOCATE_INTERVAL
      SF.thePlan = nil
      SF.planIdx = 0
      SF.planMode = "enter"
      w("leave timeout")
    end
    if SF.challengeBackoffUntil and t < SF.challengeBackoffUntil then
      SF.nextPlanAt = math.max(SF.nextPlanAt or 0, SF.challengeBackoffUntil)
    end
    updateStatus(model, phase, t)
    if phase ~= 3 then
      SF.thePlan = nil
      SF.planIdx = 0
      return
    end
    local inDist = SF.selfStreet and SF.selfStreet >= 1 and SF.selfStreet <= 9
    if inDist then
      SF.lastDistrict = SF.selfStreet
      SF.lastPos = SF.selfPos
      if t - (SF.lastSelfScanAt or 0) >= SELF_SCAN_INTERVAL then
        SF.lastSelfScanAt = t
        scanSelf(model)
      end
      if (SF.selfPower == nil or SF.needSelfScan) and t - (SF.lastSelfReqAt or 0) >= SELF_REQ_INTERVAL
         and not SF.selfReq and t >= (SF.selfReqBackoffUntil or 0) then
        sendStreetInfo(SF.selfStreet, true)
        SF.needSelfScan = false
      end
      if not SF.auto then
        SF.thePlan = nil
        SF.planIdx = 0
        return
      end
      if SF.leavePending then return end
      local currentDouble = selfStreetDouble(model)
      SF.currentDouble = currentDouble
      if currentDouble ~= false then
        SF.thePlan = nil
        SF.planIdx = 0
        return
      end
      if SF.planMode ~= "relocate" then
        SF.thePlan = nil
        SF.planIdx = 0
      end
    end
    if not SF.auto then return end
    if t < (SF.holdUntil or 0) then return end
    if not SF.thePlan and not SF.streetWait and not SF.challengePending and not SF.leavePending then
      if inDist then
        if t >= (SF.nextRelocateAt or 0) and t >= (SF.leaveBackoffUntil or 0)
           and (SF.lastInfoAt or 0) >= (SF.phaseChangedAt or 0) then
          buildRelocatePlan(model)
        end
      elseif t >= (SF.nextPlanAt or 0)
         and SF.selfStreet and SF.selfStreet > 0
         and (SF.lastInfoAt or 0) >= (SF.phaseChangedAt or 0) then
        buildPlan(model)
      end
    end
    if SF.thePlan and not SF.streetWait and not SF.challengePending and not SF.leavePending
       and t >= (SF.planNextAt or 0) then
      if SF.planIdx > #SF.thePlan then
        SF.thePlan = nil
        if SF.planMode == "relocate" then
          SF.nextRelocateAt = t + RELOCATE_INTERVAL
        else
          SF.nextPlanAt = t + PLAN_RETRY
        end
      else
        local sid = SF.thePlan[SF.planIdx]
        SF.planNextAt = t + PLAN_GAP
        sendStreetInfo(sid, false)
      end
    end
  end

  function doStreetFightTick(st)
    local ok, err = pcall(tick, st)
    if not ok then
      local msg = tostring(err)
      if SF.lastTickErr ~= msg then
        SF.lastTickErr = msg
        w("tick error " .. msg)
      end
    end
  end

  SF.debug = {
    tick = doStreetFightTick,
    buildPlan = buildPlan,
    processStreetResp = processStreetResp,
    scanSelf = scanSelf,
    extractSelfFormation = extractSelfFormation,
    getChallengeFormation = getChallengeFormation,
    sendChallenge = sendChallenge,
    sendLeave = sendLeave,
    buildRelocatePlan = buildRelocatePlan,
    selfStreetDouble = selfStreetDouble,
    requestInfo = requestInfo,
  }
end)

-- ===== «Маяк» / «Мореплавание» (Lighthouse): отправка кораблей и сбор груза =====
-- Работает только с картой, выбранной в настройках бота (lighthouse_map).
-- Только туман до 100%, затем события. Улучшения и автоисследование не используются.
pcall(function()
  log("LIGHTHOUSE block loaded")
  local LH = {
    uid = nil,
    mapID = nil,
    lastTickAt = 0,
    statusAt = 0,
    statusText = "",
    statusState = "",
    lastError = nil,
    lastErrorAt = 0,
    dispatchPending = {},
    claimPending = {},
    dispatchBackoff = {},
    claimBackoff = {},
    reserved = {},
    sent = 0,
    collected = 0,
    infoReqAt = 0,
    mapReqAt = 0,
    lastAction = "",
    lastActionAt = 0,
  }
  LIGHTHOUSE_AUTO = LH

  local FILES = "/sdcard/Android/data/com.yottagames.hdfy/files"
  local MATERIALS = {
    [21301946] = true,   -- композитные панели (трюм)
    [21301947] = true,   -- лёгкие сплавы (винт)
    [21301948] = true,   -- основные детали (трюм и винт)
  }
  local SHIP_IDLE = 0
  local SHIP_SAILING = 3
  local SHIP_UNLOADING = 5
  local CELL_FRONTIER = 2
  local TICK_INTERVAL = 1.0
  local STATUS_INTERVAL = 5.0
  local INFO_RETRY = 10.0
  local MAP_RETRY = 10.0
  local DISPATCH_PENDING_TTL = 18.0
  local CLAIM_PENDING_TTL = 25.0
  local RESERVE_TTL = 30.0
  local SETTLE_BACKOFF = 6.0

  local function now()
    return Time.time
  end

  local function playerID()
    local id = nil
    pcall(function() id = xyd.Global and xyd.Global.playerID end)
    if not id then
      pcall(function() id = playerModel():getPlayerID() end)
    end
    return tostring(id or "")
  end

  local function applyStatus(text, state)
    local t = now()
    local changed = (text ~= LH.statusText) or (state ~= LH.statusState)
    if changed or t - (LH.statusAt or 0) >= STATUS_INTERVAL then
      LH.statusText = text
      LH.statusState = state
      LH.statusAt = t
      saveStatus("lighthouse", state ~= "error", text, state)
    end
  end

  local function setError(msg)
    local s = tostring(msg or "")
    if s == LH.lastError or s == "" then return end
    LH.lastError = s
    LH.lastErrorAt = now()
    log("LIGHTHOUSE ERROR: " .. s)
  end

  local function mapIDFromSettings(st)
    local id = tonumber(st and st.lighthouse_map) or 1
    if id ~= 1 and id ~= 2 and id ~= 3 then id = 1 end
    return id
  end

  local function getModel()
    local m = nil
    local ok = pcall(function()
      m = xyd.ModelManager.get():loadModel(xyd.ModelType.LIGHTHOUSE_ACTIVITY)
    end)
    return ok and m or nil, ok and nil or "model"
  end

  local function sortedShipIDs(m)
    local ids = {}
    for id in pairs(m:getShips() or {}) do
      table.insert(ids, id)
    end
    table.sort(ids, function(a, b) return tostring(a) < tostring(b) end)
    return ids
  end

  local function targetKey(mapID, x, y)
    return tostring(mapID) .. ":" .. tostring(x) .. ":" .. tostring(y)
  end

  local function clearExpired(t)
    for k, exp in pairs(LH.dispatchPending) do
      if t > exp then LH.dispatchPending[k] = nil end
    end
    for k, exp in pairs(LH.claimPending) do
      if t > exp then LH.claimPending[k] = nil end
    end
    for k, exp in pairs(LH.reserved) do
      if t > exp then LH.reserved[k] = nil end
    end
  end

  local function pendingDispatchCount()
    local n = 0
    for _ in pairs(LH.dispatchPending) do n = n + 1 end
    return n
  end

  local function pendingClaimCount()
    local n = 0
    for _ in pairs(LH.claimPending) do n = n + 1 end
    return n
  end

  local function shipCounts(m, ids)
    local counts = { idles = 0, sailing = 0, unloading = 0, auto = 0, locked = 0 }
    for _, id in ipairs(ids) do
      local state = m:getShipState(id)
      if state == SHIP_IDLE then counts.idles = counts.idles + 1
      elseif state == SHIP_UNLOADING then counts.unloading = counts.unloading + 1
      elseif state == SHIP_SAILING then counts.sailing = counts.sailing + 1
      elseif state == 1 or state == 2 or state == 4 then counts.auto = counts.auto + 1
      elseif state == -1 then counts.locked = counts.locked + 1
      end
    end
    return counts
  end

  local function qualityOf(itemID)
    local q = 0
    pcall(function()
      q = tonumber(xyd.tables.item:getColor(itemID)) or 0
    end)
    return q
  end

  -- План груза: материалы для улучшения кораблей важнее всего,
  -- затем предметы по качеству; при равенстве — уже загруженное/более раннее.
  local function planCargo(m, task, rows, cols)
    rows = tonumber(rows) or (task and tonumber(task.rows)) or 2
    cols = tonumber(cols) or (task and tonumber(task.cols)) or 2
    local logs = (task and task.logs) or {}
    local loaded = {}
    pcall(function()
      for _, p in ipairs((task and task.receive and task.receive.placed) or {}) do
        if p and p.cargo then loaded[p.cargo] = true end
      end
    end)
    local list = {}
    local order = 0
    for li, log in ipairs(logs) do
      for _, cargo in ipairs((log and log.cargos) or {}) do
        order = order + 1
        local itemID = tonumber(cargo.itemID)
        list[#list + 1] = {
          cargo = cargo,
          itemID = itemID,
          isMaterial = (itemID and MATERIALS[itemID]) == true,
          quality = qualityOf(itemID or cargo.itemID),
          order = order,
          loaded = loaded[cargo] == true,
        }
      end
    end
    table.sort(list, function(a, b)
      if a.isMaterial ~= b.isMaterial then return a.isMaterial end
      if a.quality ~= b.quality then return a.quality > b.quality end
      if a.loaded ~= b.loaded then return a.loaded end
      return a.order < b.order
    end)
    local used = {}
    local placed = {}
    local discarded = {}
    local function cellUsed(r, c)
      return used[r] and used[r][c] == true
    end
    for _, item in ipairs(list) do
      local size = (item.cargo.isBig and 2) or 1
      local placedHere = false
      if size <= rows and size <= cols then
        for r = 1, rows - size + 1 do
          for c = 1, cols - size + 1 do
            local free = true
            for rr = r, r + size - 1 do
              for cc = c, c + size - 1 do
                if cellUsed(rr, cc) then free = false; break end
              end
              if not free then break end
            end
            if free then
              for rr = r, r + size - 1 do
                used[rr] = used[rr] or {}
                for cc = c, c + size - 1 do used[rr][cc] = true end
              end
              placed[#placed + 1] = { cargo = item.cargo, col = c, row = r }
              placedHere = true
              break
            end
          end
          if placedHere then break end
        end
      end
      if not placedHere then
        discarded[#discarded + 1] = item.cargo
      end
    end
    return placed, discarded, list
  end

  local function cargoSummary(list)
    local mats, gold, orange, purple, blue, green = 0, 0, 0, 0, 0, 0
    for _, it in ipairs(list or {}) do
      if it.isMaterial then mats = mats + 1
      elseif it.quality >= 5 then gold = gold + 1
      elseif it.quality == 4 then orange = orange + 1
      elseif it.quality == 3 then purple = purple + 1
      elseif it.quality == 2 then blue = blue + 1
      else green = green + 1
      end
    end
    return string.format("materials=%d gold=%d orange=%d purple=%d blue=%d green=%d", mats, gold, orange, purple, blue, green)
  end

  local function claimTask(m, shipID, task, t)
    if not task or not task.logs then return false end
    if not task.receive then
      local ok, err = pcall(function() m:enterReceive(task) end)
      if not ok then setError("enterReceive: " .. tostring(err)); return false end
    end
    if not task.receive then setError("no receive state"); return false end

    local placed, discarded, list = planCargo(m, task)
    local logs = task.logs or {}
    local ok, err = pcall(function() m:applyOrganize(task, placed, discarded) end)
    if not ok then
      -- На случай другой версии модели выставляем состояние напрямую.
      task.receive.placed = placed
      task.receive.discarded = discarded
      task.receive.pending = nil
    end
    task.receive.pending = nil
    task.receive.logIndex = #logs
    for _, p in ipairs(placed) do
      if p.cargo then p.cargo.identified = true end
    end
    local okClaim, sent, why = pcall(function() return m:claimReceive(task) end)
    if not okClaim then
      setError("claimReceive: " .. tostring(sent))
      return false
    end
    if not sent then
      setError("claimReceive returned false: " .. tostring(why))
      return false
    end
    LH.collected = LH.collected + #placed
    LH.lastAction = "collected ship=" .. tostring(shipID)
      .. " kept=" .. tostring(#placed) .. " discarded=" .. tostring(#discarded)
      .. " [" .. cargoSummary(list) .. "]"
    LH.lastActionAt = t
    log("LIGHTHOUSE: " .. LH.lastAction)
    return true
  end

  local function buildFrontierCandidates(m, mapID, t)
    local list = {}
    local size = tonumber(m:getMapSize(mapID)) or 0
    if size <= 0 then return list end
    local pointTable = xyd.tables.voyagePoint
    for y = 0, size - 1 do
      for x = 0, size - 1 do
        if m:getCellState(mapID, x, y) == CELL_FRONTIER then
          local pid = nil
          pcall(function() pid = pointTable:getPointIDByCell(mapID, x, y) end)
          if pid then
            local key = targetKey(mapID, x, y)
            local exp = LH.reserved[key]
            if not exp or exp <= t then
              list[#list + 1] = {
                mapID = mapID, x = x, y = y, pointID = nil, key = key,
              }
            end
          end
        end
      end
    end
    return list
  end

  local function buildEventCandidates(m, mapID, t)
    local list = {}
    for _, point in ipairs(m:getPoints(mapID) or {}) do
      local key = targetKey(mapID, point.x, point.y)
      local exp = LH.reserved[key]
      if (not exp or exp <= t) and not m:getTaskByEvent(mapID, point.id) then
        local ev = m:getEventByPoint(mapID, point.id)
        if ev then
          list[#list + 1] = {
            mapID = mapID, x = point.x, y = point.y, pointID = point.id,
            key = key, quality = tonumber(ev.quality) or 0,
            refreshTime = tonumber(ev.refreshTime) or 0,
          }
        end
      end
    end
    table.sort(list, function(a, b)
      if a.quality ~= b.quality then return a.quality > b.quality end
      if a.refreshTime ~= b.refreshTime then return a.refreshTime < b.refreshTime end
      if a.y ~= b.y then return a.y < b.y end
      return a.x < b.x
    end)
    return list
  end

  local function targetDuration(m, target, shipID)
    local ok, cost = pcall(function()
      return m:getTargetCost(target, shipID)
    end)
    if not ok then return nil end
    return tonumber(cost)
  end

  local function dispatchOne(m, shipID, target, t)
    local ok, sent, why = pcall(function() return m:dispatch(target, shipID) end)
    if not ok then
      LH.dispatchBackoff[shipID] = t + SETTLE_BACKOFF
      setError("dispatch: " .. tostring(sent))
      return false
    end
    if not sent then
      LH.dispatchBackoff[shipID] = t + SETTLE_BACKOFF
      setError("dispatch returned false: " .. tostring(why))
      return false
    end
    LH.dispatchPending[shipID] = t + DISPATCH_PENDING_TTL
    LH.dispatchBackoff[shipID] = t + SETTLE_BACKOFF
    LH.reserved[target.key] = t + RESERVE_TTL
    LH.sent = LH.sent + 1
    LH.lastAction = "dispatch ship=" .. tostring(shipID) .. " map=" .. tostring(target.mapID)
      .. " x=" .. tostring(target.x) .. " y=" .. tostring(target.y)
    LH.lastActionAt = t
    log("LIGHTHOUSE: " .. LH.lastAction)
    return true
  end

  local function processShips(m, mapID, t, progress)
    local ids = sortedShipIDs(m)
    local counts = shipCounts(m, ids)

    -- 1) Разгружаем вернувшиеся корабли: распознать и забрать груз.
    for _, shipID in ipairs(ids) do
      if m:getShipState(shipID) == SHIP_UNLOADING then
        local backoff = LH.claimBackoff[shipID] or 0
        local waiting = (LH.claimPending[shipID] or 0) > t
        if not waiting and t >= backoff then
          local task = m:getShipTask(shipID)
          if task then
            local ok = claimTask(m, shipID, task, t)
            if ok then
              LH.claimPending[shipID] = t + CLAIM_PENDING_TTL
            else
              LH.claimBackoff[shipID] = t + SETTLE_BACKOFF
            end
          end
        end
      end
    end

    -- 2) Отправляем все свободные корабли.
    local idle = {}
    for _, shipID in ipairs(ids) do
      if m:getShipState(shipID) == SHIP_IDLE then
        local blocked = (LH.dispatchPending[shipID] or 0) > t
          or (LH.dispatchBackoff[shipID] or 0) > t
        if not blocked then idle[#idle + 1] = shipID end
      end
    end
    if #idle == 0 then return counts end

    local used = {}
    if progress < 100 then
      local candidates = buildFrontierCandidates(m, mapID, t)
      for _, shipID in ipairs(idle) do
        local best, bestDur = nil, nil
        for _, target in ipairs(candidates) do
          if not used[target.key] and (LH.reserved[target.key] or 0) <= t then
            local dur = targetDuration(m, target, shipID)
            if dur and (not bestDur or dur < bestDur or
               (dur == bestDur and target.y < best.y or
                (dur == bestDur and target.y == best.y and target.x < best.x))) then
              best, bestDur = target, dur
            end
          end
        end
        if best then
          if dispatchOne(m, shipID, best, t) then used[best.key] = true end
        end
      end
    else
      local candidates = buildEventCandidates(m, mapID, t)
      local ci = 1
      for _, shipID in ipairs(idle) do
        local chosen = nil
        while ci <= #candidates do
          local target = candidates[ci]
          ci = ci + 1
          if not used[target.key] and (LH.reserved[target.key] or 0) <= t then
            chosen = target
            break
          end
        end
        if chosen then
          if dispatchOne(m, shipID, chosen, t) then used[chosen.key] = true end
        end
      end
    end

    return counts
  end

  local function tick(st)
    if not st or not st.lighthouse then return end
    local t = now()
    if t - (LH.lastTickAt or 0) < TICK_INTERVAL then return end
    LH.lastTickAt = t

    local uid = playerID()
    local mapID = mapIDFromSettings(st)
    if uid ~= LH.uid or mapID ~= LH.mapID then
      LH.uid = uid
      LH.mapID = mapID
      LH.dispatchPending = {}
      LH.claimPending = {}
      LH.dispatchBackoff = {}
      LH.claimBackoff = {}
      LH.reserved = {}
      LH.sent = 0
      LH.collected = 0
      LH.infoReqAt = 0
      LH.mapReqAt = 0
      LH.lastAction = ""
      LH.statusText = ""
      LH.statusState = ""
    end

    local m = getModel()
    if not m then return end
    if not m:isFuncOpen() then
      applyStatus("Маяк ещё не открыт", "success")
      return
    end

    if not m.infoLoaded_ then
      if not m.infoRequesting_ and t >= (LH.infoReqAt or 0) then
        LH.infoReqAt = t + INFO_RETRY
        pcall(function() m:reqInfo(true) end)
      end
      applyStatus("Маяк · загрузка данных", "running")
      return
    end
    if not m.mapLoaded_ then
      if t >= (LH.mapReqAt or 0) then
        LH.mapReqAt = t + MAP_RETRY
        pcall(function() m:reqMapInfo() end)
      end
      applyStatus("Маяк · загрузка карты", "running")
      return
    end

    clearExpired(t)
    -- Снимаем отметки ожидания, когда сервер уже применил их к кораблю.
    local ids = sortedShipIDs(m)
    for _, shipID in ipairs(ids) do
      local state = m:getShipState(shipID)
      if state ~= SHIP_IDLE then LH.dispatchPending[shipID] = nil end
      if state ~= SHIP_UNLOADING then LH.claimPending[shipID] = nil end
    end

    local mapName = m:getMapName(mapID) or ("карта " .. tostring(mapID))
    if not m:isMapUnlocked(mapID) then
      applyStatus("Маяк · " .. tostring(mapName) .. ": карта закрыта", "success")
      return
    end

    local progress = tonumber(m:getExploreRate(mapID)) or 0
    local counts = processShips(m, mapID, t, progress)
    counts = shipCounts(m, ids)
    local mode = progress >= 100 and "события" or "туман"
    local text = string.format(
      "Маяк · %s %d%% · %s · в рейсе %d · ждут груз %d · свободно %d",
      tostring(mapName), progress, mode, counts.sailing, counts.unloading, counts.idles
    )
    if LH.collected > 0 then
      text = text .. " · собрано " .. tostring(LH.collected)
    end
    local recentError = LH.lastError and (t - (LH.lastErrorAt or 0)) < 20
    if recentError then
      local errText = tostring(LH.lastError or "ошибка")
      if #errText > 80 then errText = errText:sub(1, 77) .. "..." end
      text = text .. " · ошибка: " .. errText
    end
    local state = "success"
    if pendingDispatchCount() > 0 or pendingClaimCount() > 0 then
      state = "running"
    end
    if recentError then state = "error" end
    applyStatus(text, state)
  end

  function doLighthouseTick(st)
    local ok, err = pcall(tick, st)
    if not ok then
      local s = tostring(err)
      if s ~= LH.lastTickErr then
        LH.lastTickErr = s
        log("LIGHTHOUSE TICK ERROR: " .. s)
        setError(s)
      end
    end
  end

  LH.debug = {
    tick = doLighthouseTick,
    planCargo = planCargo,
    buildFrontierCandidates = buildFrontierCandidates,
    buildEventCandidates = buildEventCandidates,
    targetDuration = targetDuration,
    claimTask = claimTask,
    state = LH,
  }
end)

