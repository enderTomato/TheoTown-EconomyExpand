
--------------------------------------------------------------------------------
-- 0. 常量与存储
--------------------------------------------------------------------------------

local STORE_KEY = 'ttEcon'                 -- 在 City.getStorage() 下的命名空间
local HISTORY_MAX = 24                     -- 每指标最多保存 24 个月度点
local MAX_EVENTS  = 60                     -- 经济日志最多保留条数

-- 劳动年龄人口占比：总人口中扣除未成年人（及退休群体）后可就业的比例（模内设定）
local LABOR_SHARE = 0.75

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- 图表缩放档位（第 -5 条：所有图表可缩放）；索引 1 = 原始大小
local ZOOM_LEVELS = { 1, 2, 4, 8 }
local function zoomClamp(i) return clamp(i, 1, #ZOOM_LEVELS) end

-- 记录一条经济事件（供「经济日志」UI 展示；全文件共用，故定义于顶部）
local function logEvent(st, text)
  st.events = st.events or {}
  table.insert(st.events, 1, { m = st.month or 0, text = text })
  while #st.events > MAX_EVENTS do
    table.remove(st.events)
  end
end

-- 涨跌配色（中国习惯：涨红跌绿）—— 供 K 线、列表、详情页共用
local UP_COLOR   = {210, 59, 59}
local DOWN_COLOR = { 46,158, 91}

local function fmtValue(key, v)
  if key == 'GDP' then
    return '¤ ' .. TheoTown.formatNumber(v, false, true)
  elseif key == 'CPI' or key == 'PPI' then
    return string.format('%.1f', v)
  elseif key == 'GINI' then
    return string.format('%.2f', v)
  elseif key == 'PCI' or key == 'MED' then
    return '¤ ' .. TheoTown.formatNumber(v, false, true)
  elseif key == 'UNE' or key == 'EMP' then
    return string.format('%.1f%%', v * 100)
  end
  return tostring(v)
end

-- 指标元数据：顺序 = 列表页显示顺序
local METRICS = {
  { key='GDP',  name='国内生产总值',   en='GDP',               color={ 46,158, 91} },
  { key='CPI',  name='居民消费价格指数', en='CPI',              color={224,138, 46} },
  { key='PPI',  name='生产者价格指数',   en='PPI',              color={139, 92,246} },
  { key='GINI', name='基尼系数',         en='GINI',             color={ 14,165,183} },
  { key='PCI',  name='人均收入',         en='Per capita income', color={ 47,111,176} },
  { key='MED',  name='中位数收入',       en='Median income',    color={224, 85,154} },
  { key='UNE',  name='失业率',           en='Unemployment',     color={210, 59, 59} },
  { key='EMP',  name='就业率',           en='Employment',       color={ 31,138, 72} },
}

local function num(v)
  if type(v) == 'number' and v == v then return v end   -- 过滤 nil / NaN
  return 0
end

--------------------------------------------------------------------------------
-- 0b. JSON 工具（提前定义：股民言论独立 JSON 槽与数据导出页共用）
--------------------------------------------------------------------------------

-- Lua 值 → JSON 字符串（支持 number/string/boolean/table/nil，含循环引用保护）
local function jsonEncode(v, seen, depth)
  depth = depth or 0
  if depth > 32 then return 'null' end
  local t = type(v)
  if t == 'nil' then return 'null' end
  if t == 'number' then
    if v ~= v or v == math.huge or v == -math.huge then return 'null' end
    return tostring(v)
  end
  if t == 'boolean' then return v and 'true' or 'false' end
  if t == 'string' then
    local s = v:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n'):gsub('\r', '\\r'):gsub('\t', '\\t')
    return '"' .. s .. '"'
  end
  if t == 'table' then
    seen = seen or {}
    if seen[v] then return 'null' end
    seen[v] = true
    local isArray, maxIdx, cnt = true, 0, 0
    for k in pairs(v) do
      cnt = cnt + 1
      if type(k) ~= 'number' then isArray = false
      elseif k > maxIdx then maxIdx = k end
    end
    if isArray and cnt == maxIdx then
      local parts = {}
      for i = 1, maxIdx do parts[#parts + 1] = jsonEncode(v[i], seen, depth + 1) end
      seen[v] = nil
      return '[' .. table.concat(parts, ',') .. ']'
    else
      local parts = {}
      for k, val in pairs(v) do
        local key = (type(k) == 'number') and ('"' .. tostring(k) .. '"') or jsonEncode(tostring(k), seen, depth + 1)
        parts[#parts + 1] = key .. ':' .. jsonEncode(val, seen, depth + 1)
      end
      seen[v] = nil
      return '{' .. table.concat(parts, ',') .. '}'
    end
  end
  return 'null'
end

-- JSON 字符串 → Lua 值（轻量递归下降；解析失败返回 nil，调用方回退内置默认）
local function jsonDecode(s)
  if type(s) ~= 'string' then return nil end
  local pos, n = 1, #s
  local function skip()
    while pos <= n and s:sub(pos, pos):match('%s') do pos = pos + 1 end
  end
  local function parseString()
    pos = pos + 1
    local out = {}
    while pos <= n do
      local ch = s:sub(pos, pos)
      if ch == '"' then pos = pos + 1; return table.concat(out) end
      if ch == '\\' then
        local nx = s:sub(pos + 1, pos + 1)
        local map = { ['"']='"', ['\\']='\\', ['/']='/', b='\b', f='\f', n='\n', r='\r', t='\t' }
        if map[nx] then
          out[#out + 1] = map[nx]; pos = pos + 2
        elseif nx == 'u' then
          local code = tonumber(s:sub(pos + 2, pos + 5), 16)
          if code and utf8 and utf8.char then out[#out + 1] = utf8.char(code) end
          pos = pos + 6
        else
          out[#out + 1] = nx; pos = pos + 2
        end
      else
        out[#out + 1] = ch; pos = pos + 1
      end
    end
    return table.concat(out)
  end
  local parseValue
  parseValue = function()
    skip()
    local ch = s:sub(pos, pos)
    if ch == '"' then return parseString() end
    if ch == '{' then
      pos = pos + 1
      local obj = {}
      skip()
      if s:sub(pos, pos) == '}' then pos = pos + 1; return obj end
      while pos <= n do
        skip()
        local k = parseString()
        skip()
        if s:sub(pos, pos) == ':' then pos = pos + 1 end
        obj[k] = parseValue()
        skip()
        local sep = s:sub(pos, pos)
        if sep == ',' then pos = pos + 1
        elseif sep == '}' then pos = pos + 1; return obj
        else return obj end
      end
      return obj
    end
    if ch == '[' then
      pos = pos + 1
      local arr = {}
      skip()
      if s:sub(pos, pos) == ']' then pos = pos + 1; return arr end
      while pos <= n do
        arr[#arr + 1] = parseValue()
        skip()
        local sep = s:sub(pos, pos)
        if sep == ',' then pos = pos + 1
        elseif sep == ']' then pos = pos + 1; return arr
        else return arr end
      end
      return arr
    end
    if s:sub(pos, pos + 3) == 'true' then pos = pos + 4; return true end
    if s:sub(pos, pos + 4) == 'false' then pos = pos + 5; return false end
    if s:sub(pos, pos + 3) == 'null' then pos = pos + 4; return nil end
    local numStr = s:sub(pos):match('^%-?%d+%.?%d*[eE]?[-+]?%d*')
    if numStr and numStr ~= '' then
      pos = pos + #numStr
      return tonumber(numStr)
    end
    pos = pos + 1
    return nil
  end
  local ok, res = pcall(parseValue)
  if ok then return res end
  return nil
end

-- 地图总人口（各级人口之和，只读官方接口）
local function totalPopulation()
  return num(City.getPeople(0)) + num(City.getPeople(1)) + num(City.getPeople(2))
end

-- 公司显示名：破产公司在名称后加"（破产）"后缀（第 -4 条）
local function companyDisplayName(co)
  if not co then return '' end
  local suffix = (co.status == 'bankrupt') and '（破产）' or ''
  return tostring(co.name) .. suffix
end

-- 按劳动年龄人口配平全体员工数（第 -1 条）：
--   目标员工总数 = 总人口 × 劳动年龄占比（扣除未成年人）；
--   按各公司营收权重分配，保证每家 >= 0、总和与目标一致。
--   仅在种群/岗位结构变化时调用，不改游戏人口。
local function rebalanceStaff(st)
  local target = math.floor(totalPopulation() * LABOR_SHARE + 0.5)
  local active = {}
  local totalW = 0
  for _, co in ipairs(st.companies) do
    local rev = num(co.finance and co.finance.revenue)
    local w = rev > 0 and rev or 1
    active[#active + 1] = { co = co, w = w }
    totalW = totalW + w
  end
  if #active == 0 then return end
  local assigned = 0
  for i, item in ipairs(active) do
    local share
    if i == #active then
      share = target - assigned                 -- 末家吸收误差，保证总和精确
    else
      share = math.floor(target * item.w / math.max(totalW, 1) + 0.5)
    end
    if share < 0 then share = 0 end            -- 员工数不为负
    item.co.staff = share
    assigned = assigned + share
  end
end

local function getStore()
  local root = City.getStorage()
  root[STORE_KEY] = root[STORE_KEY] or {}
  local st = root[STORE_KEY]

  st.settings = st.settings or {
    gdpReport   = true,
    period      = 'month',   -- month / quarter / year
    showCpi     = true,
    showPpi     = true,
    visible     = {},
    uiScale     = 1.0,       -- 界面统一缩放（界面设置滚动条调整，跟随存档）
    listing     = 'operating', -- 公司上市：always / random / operating
    simMode     = 'sim',      -- 经济模拟：sim（模内） / real（影响局内金钱）
    construction= 'deny',     -- 公司建设：allow（沿路建子公司） / deny
    language    = 'native',   -- 语言：cn / en / native（本土内联翻译）
    listingBatch= 0,          -- 随机上市批次年份（20 年一次）
    workHours   = '8',        -- 工作时长：6 / 8 / 12 / custom
    customHours = 8.0,        -- 自定义时长（<24h，保留 1 位小数）
    workDays    = 5,          -- 每周在职天数：3 / 5 / 7
  }
  -- 老存档升级：缺省值
  if st.settings.uiScale == nil then st.settings.uiScale = 1.0 end
  if st.settings.listing == nil then st.settings.listing = 'operating' end
  -- 真实模式暂未开放：无论新档或老档，一律锁定为模拟模式
  if st.settings.simMode == nil then st.settings.simMode = 'sim' end
  if st.settings.simMode ~= 'sim' then st.settings.simMode = 'sim' end
  if st.settings.construction == nil then st.settings.construction = 'deny' end
  if st.settings.language == nil then st.settings.language = 'native' end
  if st.settings.listingBatch == nil then st.settings.listingBatch = 0 end
  if st.settings.workHours == nil then st.settings.workHours = '8' end
  if st.settings.customHours == nil then st.settings.customHours = 8.0 end
  if st.settings.workDays == nil then st.settings.workDays = 5 end
  for _, m in ipairs(METRICS) do
    if st.settings.visible[m.key] == nil then
      st.settings.visible[m.key] = true
    end
  end

  st.history = st.history or {}
  for _, m in ipairs(METRICS) do
    st.history[m.key] = st.history[m.key] or {}
  end

  -- 开局全部数值为 0：价格指数不预设 100，指标/历史均为空（0）
  st.price = st.price or { cpi = 0, ppi = 0 }
  st.indicators = st.indicators or {}

  -- 模块二：公司系统数据（只存数字/布尔/字符串/表，不存函数）
  st.companies   = st.companies or {}
  st.companySeq  = st.companySeq or 0

  -- 模块三：证券市场设置 + 玩家持仓
  st.market = st.market or {
    openTime   = '09:30',
    closeTime  = '15:00',
    limitUp    = 10,     -- 涨停幅度 %
    limitDown  = 10,     -- 跌停幅度 %
    maxLeverage= 5,      -- 最大杠杆倍率
    chatterMode= 'comment', -- 股民言论展示：comment（评论式，默认） / barrage（弹幕式）
  }
  if st.market.chatterMode == nil then st.market.chatterMode = 'comment' end
  st.portfolio = st.portfolio or {}   -- { [companyId] = {shares, avgPrice, leverage} }
  st.chatter   = st.chatter or {}     -- { [companyId] = { {text,band}, ... } }（兼容旧的字符串数组）
  st.financeReport = st.financeReport or {}  -- 模组每月收支明细（净额转入模拟资金池）
  st.wageModel     = st.wageModel or {}      -- 居民收入模型缓存（见 estimateResidentIncome）

  -- 模块四：需求系统（四类货物 + 分段显示开关）
  st.demand = st.demand or {}
  st.demandShow = st.demandShow or { hold=true, need=true, pro=true, imp=true }
  st.pendingCredit = num(st.pendingCredit)
  -- 模拟资金池：买卖股票只在此模内资金结算，不触碰游戏真实金钱。
  -- 首次进入注入一笔启动资金（仅一次），此后买入扣款、卖出回款都进同一池子，可用于公司融资。
  local SIM_START_CASH = 100000
  st.simCash = num(st.simCash)
  if st.simCashSeeded == nil then
    st.simCash = st.simCash + SIM_START_CASH
    st.simCashSeeded = true
  end
  return st
end

-- 界面统一缩放：范围 0.5 ~ 1.5，默认 1.0；存于当前存档（City.getStorage），
-- 因此每个存档的窗口大小偏好彼此独立、跟随存档切换。
local UI_SCALE_MIN, UI_SCALE_MAX = 0.5, 1.5
local function getUiScale()
  local st = getStore()
  local s = tonumber(st.settings.uiScale) or 1.0
  return clamp(s, UI_SCALE_MIN, UI_SCALE_MAX)
end
local function setUiScale(v)
  local st = getStore()
  st.settings.uiScale = clamp(tonumber(v) or 1.0, UI_SCALE_MIN, UI_SCALE_MAX)
end

--------------------------------------------------------------------------------
-- 1b. 通用包装函数（系统联调层）
--     tr            : 语言切换（中文 / EN / 本土内联翻译）
--     applyCityMoney: 局内金钱调整（真实模式暂未开放，当前未接入调用）
--     listRoadPoints: 读取道路坐标（公司沿路建设用）
--------------------------------------------------------------------------------

-- 常用界面文本英文词典（未收录的词条保持中文，属渐进式本地化）
local L_EN = {
  ['统计指标']='Statistics', ['公司列表']='Companies', ['证券市场']='Stock market',
  ['需求系统']='Demand', ['设定设置']='Settings', ['经济日志']='Economic log',
  ['保存与导出']='Save & export', ['界面设置']='UI settings', ['经济设定']='Economy rules',
  ['返回']='Back', ['保存']='Save', ['关闭']='Close', ['开']='On', ['关']='Off',
  ['全选']='All', ['全不选']='None', ['缩放']='Zoom', ['公司上市']='Company listing',
  ['必然']='Always', ['随机']='Random', ['经营']='Operating', ['经济模拟']='Simulation mode',
  ['模拟']='Simulated', ['真实']='Real', ['公司建设']='Company construction',
  ['允许']='Allow', ['否认']='Deny', ['语言']='Language', ['中文']='Chinese',
  ['本土(内联翻译)']='Native (inline)', ['确认']='Confirm', ['当前']='Current',
  ['工作时长']='Working hours', ['每周天数']='Days per week', ['自定义']='Custom',
  ['6小时']='6h', ['8小时']='8h', ['12小时']='12h',
  ['3天']='3 days', ['5天']='5 days', ['7天']='7 days',
  ['修改建筑']='Change building',
  ['查看说明']='Help', ['? 查看说明']='? Help',
  ['功能总览']='Overview', ['公司系统']='Companies',
  ['需求与设定']='Demand & rules', ['操作与命令']='Guide & commands',
  ['模拟资金']='Virtual cash', ['融资']='Raise capital', ['模拟资金池']='Virtual cash pool',
}
local function tr(text)
  local mode = getStore().settings.language or 'native'
  if mode == 'en' then return L_EN[text] or text end
  if mode == 'native' and TheoTown.translateInline then
    local ok, res = pcall(TheoTown.translateInline, text)
    if ok and type(res) == 'string' and res ~= '' then return res end
  end
  return text
end

-- 局内金钱应用：
-- 扣款（delta<0）：City.spendMoney(-delta)，稳定生效。
-- 加款（delta>0）：直接 City.earnMoney(delta) 为城市增加资金（按用户指定 API）。
--   pcall 仅为该版本引擎尚未提供此函数时兜底，避免按钮崩溃；
--   同时用 getMoney 前后对比确认到账，未到账则记入 pendingCredit 并提示「待入账」。
local function applyCityMoney(delta)
  delta = math.floor(num(delta))
  if delta == 0 then return 0, true end
  if delta < 0 then
    if City.spendMoney then pcall(City.spendMoney, -delta) end
    return delta, true
  end
  local st = getStore()
  if City.earnMoney then
    local before = City.getMoney and num(City.getMoney()) or 0
    local ok = pcall(City.earnMoney, delta)
    local after = City.getMoney and num(City.getMoney()) or 0
    if ok and after > before then return delta, true end   -- earnMoney 已到账
  end
  -- earnMoney 不可用或未生效：记账兜底，不重复扣款
  st.pendingCredit = num(st.pendingCredit) + delta
  return delta, false
end

-- 前向声明：道路坐标列表（公司建设「默认沿着道路」用，定义在本节之后）
local listRoadPoints

-- 道路坐标列表（公司建设「默认沿着道路」用）
-- 前向声明：分区扫描与证券初始化（供上市/建设联调函数引用）
local scanZones
local ensureSecurities

listRoadPoints = function()
  local out = {}
  if not (City.countRoads and City.getRoad) then return out end
  local ok, count = pcall(City.countRoads)
  if not ok or type(count) ~= 'number' then return out end
  for i = 1, count do
    local ok2, x, y, level = pcall(City.getRoad, i)
    if ok2 and type(x) == 'number' and type(y) == 'number' then
      out[#out + 1] = { x = x, y = y, level = level or 0 }
    end
  end
  return out
end

--------------------------------------------------------------------------------
-- 1. GDP 与统计指标计算模型
--    产出法：GDP = 居民消费 + 商业附加值 + 工业附加值（经价格平减）
--    全部输入均来自 City 只读接口；系数为模内设定的模拟参数。
--------------------------------------------------------------------------------

local CONSUME_BY_LEVEL = { 0.35, 0.70, 1.20 }   -- 每人口月消费（模内单位）
local COMMERCE_BY_LEVEL = { 0.50, 1.10, 2.00 }   -- 每商业岗位月附加值
local INDUSTRY_BY_LEVEL = { 0.40, 0.90, 1.70 }   -- 每工业岗位月附加值
local WAGE_BY_LEVEL     = { 0.50, 1.00, 2.20 }   -- 各等级相对工资

--------------------------------------------------------------------------------
-- 1c. 居民收入模型
--     工资上限由「阶级」决定，下限由「公司盈利情况」决定；教育等级与行业作为系数。
--     就业状态分在职 / 休息 / 离职；在职工资 =
--       (下限 + (上限-下限)*随机) × (工作时长/8) × (在职天数/5) × 波动(0.95~1.20)
--     工作时长与每周天数来自经济设定，随存档保存。
--------------------------------------------------------------------------------

local CLASS_WAGE_CAP = { 0.9, 1.8, 4.0 }          -- 阶级 → 工资上限系数（年化收入基准）
local EDU_WAGE_FACTOR = { 0.85, 1.00, 1.20 }      -- 教育等级系数（模内派生：阶级越高教育越高）
local INDUSTRY_WAGE_FACTOR = {                    -- 行业系数
  ['农业']=0.80, ['制造']=0.95, ['能源']=1.15, ['建筑']=0.95,
  ['科技']=1.35, ['商业']=1.10, ['金融']=1.40, ['物流']=0.95,
  ['服务']=0.90, ['文化']=0.85,
}
local BASE_MIN_FACTOR = 0.35                      -- 公司零盈利时工资下限基准

-- 当前工作小时数：custom 限 <24h 且保留 1 位小数
local function currentWorkHours(st)
  local mode = st.settings.workHours or '8'
  if mode == 'custom' then
    return clamp(math.floor(num(st.settings.customHours) * 10 + 0.5) / 10, 0.1, 23.9)
  end
  if mode == '6' then return 6 end
  if mode == '12' then return 12 end
  return 8
end

-- 当前每周在职天数：3 / 5 / 7
local function currentWorkDays(st)
  local d = math.floor(num(st.settings.workDays))
  if d == 3 or d == 7 then return d end
  return 5
end

-- 单个居民样本工资
local function calcResidentWage(class, co, annualBase, hours, days, seed)
  local cap = annualBase * CLASS_WAGE_CAP[class] * EDU_WAGE_FACTOR[class]
  local profitPct = co and num(co.finance and co.finance.profit) or 0
  local floorW = annualBase * BASE_MIN_FACTOR * clamp(1 + profitPct / 100, 0.25, 2.5)
  if co and co.industry then
    floorW = floorW * (INDUSTRY_WAGE_FACTOR[co.industry] or 1)
  end
  if floorW > cap then floorW = cap end
  local r = num(City.noise(seed, 83))
  local base = floorW + (cap - floorW) * r
  local wave = 0.95 + num(City.noise(seed, 97)) * 0.25   -- 0.95 ~ 1.20
  return math.max(0, base * (hours / 8) * (days / 5) * wave)
end

-- 估算全体居民收入分布，产出 pci / med / gini / monthlyTotal（月度模组收入用）
local function estimateResidentIncome(st)
  local p = { num(City.getPeople(0)), num(City.getPeople(1)), num(City.getPeople(2)) }
  local pop = p[1] + p[2] + p[3]
  local empty = { pci=0, med=0, gini=0, monthlyTotal=0, samples=0 }
  if pop <= 0 then st.wageModel = empty; return empty end

  local jobs = num(City.getCommercialJobs(0)) + num(City.getCommercialJobs(1)) + num(City.getCommercialJobs(2))
             + num(City.getIndustrialJobs(0)) + num(City.getIndustrialJobs(1)) + num(City.getIndustrialJobs(2))
  -- 全市年化收入按人口摊薄为人均基准，避免把全市收入错当成单人工资
  local annualBase = math.max(0, num(City.getIncome())) * 12 / math.max(pop, 1)
  local hours = currentWorkHours(st)
  local days = currentWorkDays(st)

  local active = {}
  for _, co in ipairs(st.companies) do
    if co.status == 'active' then active[#active + 1] = co end
  end
  local labor = math.max(jobs, pop * 0.55)
  local empRate = clamp(jobs / math.max(labor, 1), 0, 1)

  local N, samples = 16, {}
  for class = 1, 3 do
    if p[class] > 0 then
      for k = 1, N do
        local seed = class * 173 + k * 29 + num(st.month) * 7
        local roll = num(City.noise(seed, 61))
        local wage = 0
        if roll < empRate then
          local co = (#active > 0) and active[(seed % #active) + 1] or nil
          wage = calcResidentWage(class, co, annualBase, hours, days, seed)
        elseif roll < empRate + 0.12 then
          -- 休息：仅保留下限的一小部分
          wage = annualBase * BASE_MIN_FACTOR * 0.25 * (hours / 8) * (days / 5)
        end
        -- 离职：工资 0
        samples[#samples + 1] = { wage = wage, weight = p[class] / N }
      end
    end
  end

  local totalW, sumW = 0, 0
  for _, s in ipairs(samples) do
    totalW = totalW + s.wage * s.weight
    sumW = sumW + s.weight
  end
  local pci = math.max(0, totalW / math.max(sumW, 1))

  table.sort(samples, function(a, b) return a.wage < b.wage end)
  local acc, med = 0, 0
  for _, s in ipairs(samples) do
    acc = acc + s.weight
    if acc >= sumW / 2 then med = s.wage; break end
  end
  med = math.max(0, med)

  local absSum = 0
  for _, a in ipairs(samples) do
    for _, b in ipairs(samples) do
      absSum = absSum + a.weight * b.weight * math.abs(a.wage - b.wage)
    end
  end
  local mean = totalW / math.max(sumW, 1)
  local gini = clamp(absSum / (2 * math.max(mean, 1) * math.max(sumW, 1)), 0, 1)

  local result = {
    pci = pci, med = med, gini = gini,
    monthlyTotal = pci * pop / 12, samples = #samples,
  }
  st.wageModel = result
  return result
end

local function computeIndicators()
  local st = getStore()
  local p = { num(City.getPeople(0)), num(City.getPeople(1)), num(City.getPeople(2)) }
  local pop = p[1] + p[2] + p[3]
  local c = { num(City.getCommercialJobs(0)), num(City.getCommercialJobs(1)), num(City.getCommercialJobs(2)) }
  local i = { num(City.getIndustrialJobs(0)), num(City.getIndustrialJobs(1)), num(City.getIndustrialJobs(2)) }
  local jobs = c[1] + c[2] + c[3] + i[1] + i[2] + i[3]
  local monthlyIncome = num(City.getIncome())
  local annualIncome = math.max(0, monthlyIncome) * 12   -- 收入非负（人均/中位数不得为负）

  -- 价格平减指数：CPI 作为 GDP 平减因子的近似
  local deflator = clamp(st.price.cpi / 100, 0.2, 5)

  -- GDP（月度产出 → 年化）
  local consume  = p[1]*CONSUME_BY_LEVEL[1] + p[2]*CONSUME_BY_LEVEL[2] + p[3]*CONSUME_BY_LEVEL[3]
  local commerce = c[1]*COMMERCE_BY_LEVEL[1] + c[2]*COMMERCE_BY_LEVEL[2] + c[3]*COMMERCE_BY_LEVEL[3]
  local industry = i[1]*INDUSTRY_BY_LEVEL[1] + i[2]*INDUSTRY_BY_LEVEL[2] + i[3]*INDUSTRY_BY_LEVEL[3]
  local gdp = (consume + commerce + industry) * 12 / deflator

  -- 居民收入：按阶级/教育/行业/就业状态/公司盈利模拟（工作时长与天数见经济设定）
  local wageModel = estimateResidentIncome(st)
  local pci = wageModel.pci
  local med = wageModel.med
  local gini = wageModel.gini

  -- 失业 / 就业：劳动人口取岗位数与人口 * 0.55 的较大者
  local labor = math.max(jobs, pop * 0.55)
  local unemployed = math.max(0, labor - jobs)
  local une = clamp(unemployed / math.max(labor, 1), 0, 1)
  local emp = 1 - une

  -- 开局归零：没有任何人口时全部指标为 0（就业率也不默认 100%），价格指数保持 0 不漂移
  if pop <= 0 then
    st.price.cpi, st.price.ppi = 0, 0
    st.indicators = { GDP=0, CPI=0, PPI=0, GINI=0, PCI=0, MED=0, UNE=0, EMP=0 }
    return st.indicators
  end

  -- CPI / PPI 价格指数：以收入压力与产出缺口做温和漂移（模内模拟）
  -- 起点为 0：首次有居民时以 100 为基准初始化，之后才做漂移
  if st.price.cpi <= 0 then st.price.cpi = 100 end
  if st.price.ppi <= 0 then st.price.ppi = 100 end
  local demandPressure = (annualIncome / math.max(pop * 200, 1)) - 1
  local supplyGap = clamp(jobs / math.max(pop * 0.55, 1) - 1, -0.5, 0.5)
  st.price.cpi = clamp(st.price.cpi * (1 + 0.01*demandPressure + 0.02*supplyGap), 40, 400)
  st.price.ppi = clamp(st.price.ppi * (1 + 0.015*supplyGap + 0.005*demandPressure), 40, 400)

  st.indicators = {
    GDP  = gdp,
    CPI  = st.price.cpi,
    PPI  = st.price.ppi,
    GINI = gini,
    PCI  = pci,
    MED  = med,
    UNE  = une,
    EMP  = emp,
  }
  return st.indicators
end

local function pushHistory()
  local st = getStore()
  local ind = computeIndicators()
  for _, m in ipairs(METRICS) do
    local arr = st.history[m.key]
    arr[#arr + 1] = ind[m.key]
    while #arr > HISTORY_MAX do table.remove(arr, 1) end
  end
end

-- 开局历史保持全 0：不再预置伪数据点，图表从空开始，随每月结算累积真实数据。
local function seedHistory()
  -- 保留空函数以兼容调用点；历史数据由 pushHistory() 在每次 nextMonth 时逐月追加。
end

--------------------------------------------------------------------------------
-- 2. 可复用 Canvas 绘制函数
--------------------------------------------------------------------------------

-- 迷你趋势线：在 canvas 的可绘制区域 (x,y,w,h) 内绘制 series
local function drawSparkline(self, x, y, w, h, series, color)
  Drawing.setClipping(x, y, w, h)
  Drawing.setColor(255, 255, 255)
  Drawing.drawRect(x, y, w, h)
  if series and #series >= 2 then
    local minv, maxv = math.huge, -math.huge
    for i = 1, #series do
      local v = num(series[i])
      if v < minv then minv = v end
      if v > maxv then maxv = v end
    end
    local span = maxv - minv
    if span < 1e-9 then span = 1 end
    local n = #series
    local px, py = nil, nil
    Drawing.setColor(color[1], color[2], color[3])
    for i = 1, n do
      local cx = x + 1 + (i - 1) / (n - 1) * (w - 2)
      local cy = y + h - 2 - (series[i] - minv) / span * (h - 4)
      if px then Drawing.drawLine(px, py, cx, cy, 1) end
      px, py = cx, cy
    end
  end
  Drawing.resetClipping()
  Drawing.reset()
end

-- 多折线共轴图表：在 (x,y,w,h) 内画网格、坐标轴与多条归一化折线
-- lines = { {key='GDP', data={...}, color={r,g,b}, on=true}, ... }
-- labels = X 轴刻度文字表；period 仅用于选择 X 轴标签密度
local function drawMultiLineChart(x, y, w, h, lines, labels)
  local white = {255, 255, 255}
  Drawing.setClipping(x, y, w, h)
  Drawing.setColor(white[1], white[2], white[3])
  Drawing.drawRect(x, y, w, h)

  local L, R, T, B = 48, 12, 16, 30          -- 四边距，留出坐标轴空间
  local pw, ph = w - L - R, h - T - B
  if pw <= 0 or ph <= 0 then
    Drawing.resetClipping(); Drawing.reset(); return
  end

  -- Y 轴上界 = 当前显示指标数据中的最大值（纵轴随数值变化）
  local axisMax = 0
  for _, ln in ipairs(lines) do
    if ln.on and ln.data then
      for i = 1, #ln.data do
        local v = num(ln.data[i])
        if v > axisMax then axisMax = v end
      end
    end
  end
  if axisMax <= 0 then axisMax = 1 end
  local axisKey = (lines[1] and lines[1].key) or 'GDP'
  Drawing.setColor(236, 239, 243)
  for i = 0, 4 do
    local gy = y + T + ph * i / 4
    Drawing.drawRect(x + L, gy, pw, 1)
  end
  Drawing.setColor(154, 166, 177)
  for i = 0, 4 do
    local gy = y + T + ph * i / 4
    Drawing.drawText(fmtValue(axisKey, axisMax * (4 - i) / 4), x + L - 44, gy - 6)
  end

  -- X 轴基线
  Drawing.setColor(214, 220, 227)
  Drawing.drawRect(x + L, y + T, 1, ph)
  Drawing.drawRect(x + L, y + T + ph, pw, 1)
  if labels then
    for i = 1, #labels do
      local lx = x + L + pw * (i - 0.5) / #labels
      Drawing.drawText(labels[i], lx - 8, y + T + ph + 8)
    end
  end

  -- 各折线：在自身 [min,max] 内归一化到绘图区，实现共轴叠加
  for _, ln in ipairs(lines) do
    if ln.on and ln.data and #ln.data >= 2 then
      local n = #ln.data
      local px, py = nil, nil
      Drawing.setColor(ln.color[1], ln.color[2], ln.color[3])
      for i = 1, n do
        local cx = x + L + pw * (i - 0.5) / n
        local cy = y + T + ph - clamp(num(ln.data[i]) / axisMax, 0, 1) * (ph - 8) - 4
        if px then Drawing.drawLine(px, py, cx, cy, 2) end
        px, py = cx, cy
      end
      -- 数据点
      for i = 1, n do
        local cx = x + L + pw * (i - 0.5) / n
        local cy = y + T + ph - clamp(num(ln.data[i]) / axisMax, 0, 1) * (ph - 8) - 4
        Drawing.drawRect(cx - 2, cy - 2, 4, 4)
      end
    end
  end
  Drawing.resetClipping()
  Drawing.reset()
end

-- K 线图：蜡烛(实体) + 影线 + 成交量柱 + MA5/MA10 均线
-- bars = { {o=开, h=高, l=低, c=收, v=量}, ... }；按中国习惯 涨红跌绿
local function drawCandlestick(x, y, w, h, bars)
  Drawing.setClipping(x, y, w, h)
  Drawing.setColor(255, 255, 255)
  Drawing.drawRect(x, y, w, h)
  if not bars or #bars < 1 then
    Drawing.resetClipping(); Drawing.reset(); return
  end

  local L, R, T, foot = 40, 8, 8, 14
  local volH, gap = 42, 12
  local priceH = h - T - volH - gap - foot
  local pw = w - L - R
  if pw <= 0 or priceH <= 0 then
    Drawing.resetClipping(); Drawing.reset(); return
  end

  -- 价格范围
  local mn, mx = math.huge, -math.huge
  for _, b in ipairs(bars) do
    local lo, hi = num(b.l), num(b.h)
    if lo < mn then mn = lo end
    if hi > mx then mx = hi end
  end
  local pad = (mx - mn) * 0.06
  mn, mx = mn - pad, mx + pad
  local span = mx - mn
  if span < 1e-9 then span = 1 end
  local function Y(v) return y + T + priceH - (v - mn) / span * priceH end

  -- 网格 + 价格刻度
  Drawing.setColor(238, 241, 244)
  for i = 0, 4 do
    Drawing.drawRect(x + L, y + T + priceH * i / 4, pw, 1)
  end
  Drawing.setColor(154, 166, 177)
  for i = 0, 4 do
    local label = string.format('%.0f', mx - span * i / 4)
    Drawing.drawText(label, x + L - 6 - #label * 5, y + T + priceH * i / 4 - 5)
  end

  -- 成交量上限
  local maxVol = 1
  for _, b in ipairs(bars) do if num(b.v) > maxVol then maxVol = num(b.v) end end

  local n = #bars
  local step = pw / n
  local bw = math.max(2, step * 0.62)

  -- 均线 MA(p)：收盘价简单移动平均
  local function drawMA(p, color)
    if n < p then return end
    Drawing.setColor(color[1], color[2], color[3])
    local px, py = nil, nil
    for i = p, n do
      local sum = 0
      for k = i - p + 1, i do sum = sum + num(bars[k].c) end
      local avg = sum / p
      local cx = x + L + step * (i - 0.5)
      local cy = Y(avg)
      if px then Drawing.drawLine(px, py, cx, cy, 1) end
      px, py = cx, cy
    end
  end
  drawMA(5, {224,138,46})
  drawMA(10, {139, 92,246})

  -- 蜡烛 + 影线 + 成交量柱
  for i, b in ipairs(bars) do
    local cx = x + L + step * (i - 0.5)
    local up = num(b.c) >= num(b.o)
    local col = up and UP_COLOR or DOWN_COLOR
    Drawing.setColor(col[1], col[2], col[3])
    -- 影线（1px 竖线）
    Drawing.drawRect(cx, Y(num(b.h)), 1, math.max(1, Y(num(b.l)) - Y(num(b.h))))
    -- 实体（矩形）
    local top = Y(math.max(num(b.o), num(b.c)))
    local bot = Y(math.min(num(b.o), num(b.c)))
    Drawing.drawRect(cx - bw/2, top, bw, math.max(1, bot - top))
    -- 成交量柱（半透明用alpha近似：直接用较浅色）
    local vh = num(b.v) / maxVol * volH
    Drawing.setColor(col[1], col[2], col[3])
    Drawing.drawRect(cx - bw/2, y + h - foot - vh, bw, vh)
  end

  -- 图例
  Drawing.setColor(154, 166, 177)
  Drawing.drawText('MA5', x + L, y + h - foot + 2)
  Drawing.setColor(154, 166, 177)
  Drawing.drawText('MA10', x + L + 40, y + h - foot + 2)
  Drawing.resetClipping()
  Drawing.reset()
end

-- 由价格序列生成 K 线 bars（模内模拟：从收盘价推导开高低收与成交量）
local function makeBars(closes)
  local bars = {}
  local prev = closes[1] or 100
  for i, c in ipairs(closes) do
    local o = prev
    local wiggle = math.abs(c) * 0.012
    local hi = math.max(o, c) + wiggle * (0.3 + City.noise(i, 77) * 0.7)
    local lo = math.min(o, c) - wiggle * (0.3 + City.noise(i, 91) * 0.7)
    local vol = 800 + City.noise(i, 53) * 9000
    bars[i] = { o=o, h=hi, l=math.max(0.01, lo), c=c, v=vol }
    prev = c
  end
  return bars
end

-- 需求多段进度条：持有(蓝)/自产(绿)/进口(橙) 堆叠；需求(红)用竖线标记
-- segs = { hold, pro, imp, need }；show = { hold, pro, imp, need } 控制各段显隐
local SEG_COLORS = {
  hold = { 47,111,176},   -- 持有：蓝
  need = {210, 59, 59},   -- 需求：红
  imp  = {224,138, 46},   -- 进口：橙
  pro  = { 31,138, 72},   -- 自产：绿
}
local function drawDemandBar(x, y, w, h, segs, show, zoomIdx)
  Drawing.setClipping(x, y, w, h)
  -- 底槽
  Drawing.setColor(237, 240, 243)
  Drawing.drawRect(x, y + h/2 - 6, w, 12)
  local hold, pro, imp, need = num(segs.hold), num(segs.pro), num(segs.imp), num(segs.need)
  -- 缩放档位越大，数值轴上限越小＝条越长（放大局部差异）
  local factor = ZOOM_LEVELS[zoomIdx or 1]
  local max = math.max(need, hold + imp, 1) / factor
  if max < 1 then max = 1 end

  -- 堆叠段：持有 → 自产 → 进口
  local cx = x
  local stack = {
    {key='hold', v=hold},
    {key='pro',  v=pro},
    {key='imp',  v=imp},
  }
  for _, s in ipairs(stack) do
    if show[s.key] then
      local bw = s.v / max * w
      local col = SEG_COLORS[s.key]
      Drawing.setColor(col[1], col[2], col[3])
      Drawing.drawRect(cx, y + h/2 - 6, bw, 12)
      cx = cx + bw
    end
  end
  -- 需求标记线（红色竖线）
  if show.need then
    local nx = x + need / max * w
    local col = SEG_COLORS.need
    Drawing.setColor(col[1], col[2], col[3])
    Drawing.drawRect(nx - 1, y + h/2 - 8, 2, 16)
  end
  Drawing.resetClipping()
  Drawing.reset()
end

-- 缩放取数（第 -5 条通用）：zoomIdx 越大显示的数据点越少＝越放大细节；
-- 返回序列末尾的一段，长度 = ceil(#arr / 档位倍率)，保证至少 2 点。
local function zoomWindow(arr, zoomIdx)
  if not arr or #arr == 0 then return {} end
  local factor = ZOOM_LEVELS[zoomClamp(zoomIdx)]
  local want = math.ceil(#arr / factor)
  if want < 2 then want = 2 end
  if want >= #arr then return arr end
  local out, first = {}, #arr - want + 1
  for i = first, #arr do out[#out + 1] = arr[i] end
  return out
end

-- X 轴标签：按可见点数生成 -n..-1（相对月份）
local function relativeLabels(n)
  local labels = {}
  local step = math.max(1, math.floor(n / 6))
  for i = 1, n do
    if (i - 1) % step == 0 or i == n then
      labels[i] = (i == n) and '今' or ('-' .. tostring(n - i))
    else
      labels[i] = ''
    end
  end
  return labels
end

--------------------------------------------------------------------------------
-- 2b. 可拖动窗口（Mac 风格）：替代 GUI.createDialog
--     返回一个仿 dialog 对象：{ window, content, close, onClose }
--     content 尺寸与原生对话框一致（默认 772x510），因此各页面组件坐标无需改动。
--------------------------------------------------------------------------------

local WIN_TITLE_H = 36   -- 标题栏高度（窗口总高 = h + 此值，会随缩放）

-- 缩放代理：把 GUI 容器包装一层，拦截 addXxx 的坐标与尺寸参数，按当前
-- uiScale 等比缩放后转发给真实对象；其余方法原样转发。这样 11 个页面里
-- 上百个硬编码坐标无需改动即可统一缩放。真实对象始终由闭包持有，保证
-- 回调（onClick/onDraw 等）里的 self 仍是有效的原生 GUI 对象。
local ADD_METHODS = {
  addPanel=true, addCanvas=true, addButton=true, addLabel=true,
  addListBox=true, addSlider=true, addTextField=true, addIcon=true,
  addLayout=true, addTextFrame=true,
}
local function wrapScaled(real, scale)
  if not real then return real end
  local proxy = {}
  return setmetatable(proxy, {
    __index = function(_, k)
      local value = real[k]
      if ADD_METHODS[k] and type(value) == 'function' then
        return function(_, a)
          a = a or {}
          local s = {}
          for key, v in pairs(a) do
            if key == 'x' or key == 'y' or key == 'width' or key == 'height' then
              s[key] = v * scale
            else
              s[key] = v
            end
          end
          -- 递归包装子组件：行内 addLabel/addButton/addCanvas 的坐标同样缩放
          return wrapScaled(value(real, s), scale)
        end
      end
      if type(value) == 'function' then
        return function(_, ...) return value(real, ...) end
      end
      return value
    end,
    __newindex = function(_, k, v) real[k] = v end,
  })
end

local function createDraggableWindow(args)
  args = args or {}
  local scale = getUiScale()
  local w = math.floor((args.width or 772) * scale)
  local h = math.floor((args.height or 510) * scale)
  local th = math.floor(WIN_TITLE_H * scale)
  local title = args.title or ''
  local root = GUI.getRoot()

  -- 默认居中偏上，避开左侧工具栏
  local sw = root.getWidth and root:getWidth() or 1024
  local sh = root.getHeight and root:getHeight() or 576
  local px = math.floor((sw - w) / 2)
  local py = math.floor((sh - (h + th)) / 2)
  if px < 8 then px = 8 end
  if py < 8 then py = 8 end

  local win = root:addPanel{ x=px, y=py, width=w, height=h + th }
  local content = win:addPanel{ x=0, y=th, width=w, height=h }

  local obj = { window=win, content=wrapScaled(content, scale), onClose=args.onClose }
  local closed = false
  local function doClose()
    if closed then return end
    closed = true
    if obj.onClose then obj.onClose() end
    if win:isValid() then win:delete() end
  end
  obj.close = doClose

  -- 标题栏：自绘 Mac 风格三色圆点 + 标题；onUpdate 用触点位移拖动窗口
  win:addCanvas{
    x=0, y=0, width=w, height=th,
    onDraw = function(self, x, y, cw, ch)
      Drawing.setClipping(x, y, cw, ch)
      Drawing.setColor(38, 44, 56)
      Drawing.drawRect(x, y, cw, ch)
      Drawing.setColor(72, 82, 98)
      Drawing.drawRect(x, y + ch - 1, cw, 1)
      local cy = y + ch / 2
      local d = 12 * scale                 -- 圆点直径随缩放
      local gap = 20 * scale
      Drawing.setColor(237, 106, 94)  Drawing.drawCircle(x+16*scale, cy-d/2, d, d, 1)
      Drawing.setColor(245, 191, 79)  Drawing.drawCircle(x+16*scale+gap, cy-d/2, d, d, 1)
      Drawing.setColor(102, 194, 102) Drawing.drawCircle(x+16*scale+gap*2, cy-d/2, d, d, 1)
      Drawing.setColor(235, 235, 235)
      Drawing.drawText(title, x + 80 * scale, cy - d/2)
      Drawing.resetClipping()
      Drawing.reset()
    end,
    onUpdate = function(self)
      local tx, ty, fx, fy, sx, sy, time = self:getTouchPoint()
      if not time then return end   -- 无触点时不移动
      px = px + sx
      py = py + sy
      if px < 0 then px = 0 end
      if py < 0 then py = 0 end
      win:setPosition(px, py)
    end,
  }

  -- 红点：点击关闭窗口（坐标随缩放）
  win:addButton{
    x=10*scale, y=(th-12*scale)/2, width=12*scale, height=12*scale,
    text='', onClick=doClose,
  }

  return obj
end

--------------------------------------------------------------------------------
-- 3. UI：统计指标列表页
--    对话框尺寸 772 x 510；以下坐标相对 dialog.content（= HTML 坐标 - 126,44）
--------------------------------------------------------------------------------

local statsDialog = nil

local function openStatsList()
  if statsDialog and statsDialog.content and statsDialog.content:isValid() then
    return
  end

  local st = getStore()
  computeIndicators()

  local dlg = createDraggableWindow{
    icon      = Icon.SETTINGS,
    title     = '统计指标',
    width     = 772,
    height    = 510,
    closeable = true,
    pause     = false,
    onClose   = function() statsDialog = nil end,
  }
  statsDialog = dlg
  local c = dlg.content

  -- 标题 Label
  local title = c:addLabel{ x=14, y=10, width=320, height=30, text='统计指标' }
  if Font and Font.BIG then title:setFont(Font.BIG) end


  -- 图表缩放档位（闭包内共享，onDraw 每帧读取，无需手动重绘）
  local statsZoom = 1

  -- 指标开关：METRICS 8 项，两行每行 4 个；色块 + 名称 + 开关
  local toggles = {}
  for i, m in ipairs(METRICS) do
    local col = (i - 1) % 4
    local rowi = math.floor((i - 1) / 4)
    local bx = 14 + col * 185
    local by = 68 + rowi * 40
    local color = m.color
    -- 色块
    c:addCanvas{
      x=bx, y=by+6, width=12, height=12,
      onDraw = function(self, rx, ry, rw, rh)
        Drawing.setColor(color[1], color[2], color[3]); Drawing.drawRect(rx, ry, rw, rh)
        Drawing.reset()
      end,
    }
    -- 指标名 + 当前值
    c:addLabel{ x=bx+16, y=by, width=100, height=16,
                text=m.name .. '  ' .. fmtValue(m.key, num(st.indicators[m.key])) }
    -- 开关按钮（toggle）
    local visible = st.settings.visible
    toggles[m.key] = c:addButton{
      x=bx+126, y=by-2, width=52, height=22,
      text = visible[m.key] and '开' or '关',
      isPressed = function() return visible[m.key] end,
      onClick = function(self)
        visible[m.key] = not visible[m.key]
        self:setText(visible[m.key] and '开' or '关')
      end,
    }
  end

  -- 叠加图表 Canvas：一图多折线，复用 drawMultiLineChart
  c:addCanvas{
    x=14, y=152, width=744, height=286,
    onDraw = function(self, gx, gy, gw, gh)
      local lines = {}
      for _, m in ipairs(METRICS) do
        if st.settings.visible[m.key] then
          lines[#lines + 1] = {
            key = m.key, data = zoomWindow(st.history[m.key], statsZoom),
            color = m.color, on = true,
          }
        end
      end
      local sample = zoomWindow(st.history.GDP, statsZoom)
      drawMultiLineChart(gx, gy, gw, gh, lines, relativeLabels(#sample))
    end,
  }

  -- 缩放控制：－ / ＋ / 倍率（第 -5 条）
  local zoomLbl = c:addLabel{ x=250, y=446, width=80, height=30,
                              text='缩放 ×' .. ZOOM_LEVELS[statsZoom] }
  local function applyZoom(delta)
    statsZoom = zoomClamp(statsZoom + delta)
    zoomLbl:setText('缩放 ×' .. ZOOM_LEVELS[statsZoom])
  end
  c:addButton{ x=14, y=444, width=54, height=34, text='－',
               onClick=function() applyZoom(-1) end }
  c:addButton{ x=74, y=444, width=54, height=34, text='＋',
               onClick=function() applyZoom(1) end }

  -- 全选 / 全不选
  c:addButton{ x=340, y=444, width=90, height=34, text='全选',
    onClick=function()
      for _, m in ipairs(METRICS) do st.settings.visible[m.key] = true; toggles[m.key]:setText('开') end
    end }
  c:addButton{ x=436, y=444, width=90, height=34, text='全不选',
    onClick=function()
      for _, m in ipairs(METRICS) do st.settings.visible[m.key] = false; toggles[m.key]:setText('关') end
    end }

  -- 返回
  c:addButton{ x=638, y=444, width=120, height=34, text='返回',
               onClick=function() dlg.close() end }
end

local listBindableBuildings       -- function() -> { {x=..,y=..,type=..}, ... }
local pickFreeBuilding            -- function(st) -> building or nil

-- 建筑枚举：遍历全城建筑，挑出可绑定公司的商业/工业建筑坐标（官方只读 API）。
-- 一栋建筑只能绑定一家公司；返回所有候选，由 pickFreeBuilding 过滤已占用者。
listBindableBuildings = function()
  local out = {}
  if not (City.countBuildings and City.getBuilding) then return out end
  local ok, count = pcall(City.countBuildings)
  if not ok or type(count) ~= 'number' then return out end
  local seen = {}
  for i = 1, count do
    local ok2, x, y = pcall(City.getBuilding, i)
    if ok2 and type(x) == 'number' and type(y) == 'number' then
      local key = x .. ',' .. y
      if not seen[key] then
        seen[key] = true
        local btype = nil
        local d = Tile and Tile.getBuildingDraft and Tile.getBuildingDraft(x, y)
        if d then
          local ok3, isC = pcall(function() return d:isCommercial() end)
          local ok4, isI = pcall(function() return d:isIndustrial() end)
          if ok3 and isC then btype = '商业'
          elseif ok4 and isI then btype = '工业' end
        end
        if btype then out[#out + 1] = { x=x, y=y, type=btype } end
      end
    end
  end
  return out
end

-- 取一栋尚未绑定公司的建筑：按公司已有 building 坐标排除占用者
pickFreeBuilding = function(st)
  local used = {}
  for _, co in ipairs(st.companies) do
    if co.building and co.building.x and co.building.y then
      used[co.building.x .. ',' .. co.building.y] = true
    end
  end
  for _, b in ipairs(listBindableBuildings()) do
    if not used[b.x .. ',' .. b.y] then return b end
  end
  return nil
end

local INDUSTRIES = {'科技','制造','商业','金融','能源','服务','物流','文化','建筑','农业'}
local NAME_A = {'蓝港','大河','阳光','金城','绿源','悦生活','远航','云顶','磐石','丰年',
                '新星','长风','海纳','星辰','宏图'}
local NAME_B = {'科技','制造','商业','金融','能源','服务','物流','传媒','建筑','农业',
                '实业','集团','控股','网络','发展'}

-- 公司「自动成立」的初始种子：读取城市商业/工业岗位规模决定公司数量与体量
-- 后续模块 8 的 tick 决策在此结构上做贷款/融资/收购/上市/破产
-- 商业 + 办公岗位总量（TheoTown 的办公区 = 高等级商业区，用 getCommercialJobs 分级读取）
local function commercialJobs()
  return num(City.getCommercialJobs(0)) + num(City.getCommercialJobs(1)) + num(City.getCommercialJobs(2))
end

-- 造一家公司（供首次初始化与月度扩张复用）
-- building 必填：每家公司绑定一栋真实建筑；industry 优先按建筑类型归类
local function makeCompany(st, seed, building)
  st.companySeq = st.companySeq + 1
  local name = NAME_A[(seed % #NAME_A) + 1] .. NAME_B[((seed * 7) % #NAME_B) + 1]
  local industry
  if building and building.type == '工业' then
    industry = ({'制造','能源','建筑','农业'})[(seed % 4) + 1]
  elseif building and building.type == '商业' then
    industry = ({'商业','金融','物流','服务','文化'})[(seed % 5) + 1]
  else
    industry = INDUSTRIES[((seed * 3) % #INDUSTRIES) + 1]
  end
  local n  = City.noise(seed * 0.61, 11)
  local rev = math.floor(20000 + n * 200000)
  local profitPct = (City.noise(seed * 0.33, 23) - 0.45) * 40   -- 约 -18% ~ +22%
  local staffN = math.floor(50 + City.noise(seed * 0.77, 31) * 900)
  local hist = {}
  for k = 1, 16 do
    hist[k] = profitPct + (City.noise(seed + k * 0.29, 41) - 0.5) * 8
  end
  return {
    id           = string.format('co_%04d', st.companySeq),
    name         = name,
    industry     = industry,
    owner        = (seed % 3 == 0) and 1 or 0,        -- 0=玩家 1=AI
    shareholders = { {name='创始人', pct=51}, {name='公众', pct=49} },
    staff        = staffN,
    building     = building and { x=building.x, y=building.y, type=building.type } or nil,  -- 一家公司绑定一栋建筑
    finance      = {
      revenue = rev,
      cost    = math.floor(rev * (1 - profitPct / 100)),
      profit  = profitPct,
      equity  = rev * 3,
      debt    = math.floor(rev * 0.5),
    },
    history   = { profit = hist },
    favorite  = false,
    relations = {},
    listed    = false, price = 0, shares = 1000,       -- 模块三/六 证券市场预留
    status    = 'active',                              -- active / bankrupt / acquired
    seed      = seed,
  }
end

-- 公司诞生三条件（缺一不可）：
--   1) 人口 > 0；2) 市场需求 > 0（存在未满足的需求缺口）；3) 就业需求 > 0（商业/工业岗位 > 0）
-- 市场需求用 st.demand 中「need > hold」判定；就业需求用岗位总量判定。
-- 满足三条件只是必要前提，真正诞生还需要有一栋空闲建筑可绑定（一家公司绑定一栋建筑）。
canCreateCompany = function(st)
  st = st or getStore()
  if totalPopulation() <= 0 then return false end             -- 条件1：人口
  local jobs = commercialJobs() +
      num(City.getIndustrialJobs(0)) + num(City.getIndustrialJobs(1)) + num(City.getIndustrialJobs(2))
  if jobs <= 0 then return false end                          -- 条件3：就业需求
  local hasMarketNeed = false                                 -- 条件2：市场需求
  for _, byGood in pairs(st.demand or {}) do
    if type(byGood) == 'table' then
      for _, d in pairs(byGood) do
        if type(d) == 'table' and num(d.need) > num(d.hold) + 1e-9 then
          hasMarketNeed = true; break
        end
      end
    end
    if hasMarketNeed then break end
  end
  return hasMarketNeed
end

-- 首次进入城市：按现有商业/工业岗位规模播下种子公司，并记录岗位基准
-- 三条件缺一不可；每家公司绑定一栋空闲建筑，无空闲建筑则不诞生。
local function ensureCompanies()
  local st = getStore()
  if st.jobBaseline == nil then st.jobBaseline = commercialJobs() end
  if #st.companies > 0 then return end
  if not canCreateCompany(st) then return end   -- 三条件任一不满足：不诞生公司
  local jobs = commercialJobs() +
      num(City.getIndustrialJobs(0)) + num(City.getIndustrialJobs(1)) + num(City.getIndustrialJobs(2))
  local count = clamp(math.floor(jobs / 120) + 3, 1, 12)
  for _ = 1, count do
    local b = pickFreeBuilding(st)
    if not b then break end                    -- 无空闲建筑：停止建公司
    st.companies[#st.companies + 1] = makeCompany(st, st.companySeq + 1, b)
  end
  rebalanceStaff(st)   -- 第 -1 条：员工总数与地图劳动年龄人口匹配
end

-- 建议-1：公司跟随商业区/办公区创建——每月检测商业岗位增量，按增量新设公司。
-- 三条件缺一不可；每家公司绑定一栋空闲建筑。
local function syncCompaniesWithZones()
  local st = getStore()
  if st.jobBaseline == nil then st.jobBaseline = commercialJobs() end
  local nowJobs = commercialJobs()
  local delta = nowJobs - st.jobBaseline
  if delta >= 120 and #st.companies < 24 and canCreateCompany(st) then
    local add = math.min(math.floor(delta / 120), 24 - #st.companies)
    for _ = 1, add do
      local b = pickFreeBuilding(st)
      if not b then break end                  -- 无空闲建筑：停止
      local co = makeCompany(st, st.companySeq + 1 + math.floor(nowJobs), b)
      st.companies[#st.companies + 1] = co
      logEvent(st, string.format('商业/办公区扩张，%s 成立于 (%d,%d)', co.name, b.x, b.y))
    end
    st.jobBaseline = nowJobs
    rebalanceStaff(st)
  elseif delta < 0 then
    st.jobBaseline = nowJobs
  end
  rebalanceStaff(st)
end

-- 通过 id 查找公司（返回索引与公司对象）
local function findCompany(id)
  local st = getStore()
  for i, co in ipairs(st.companies) do
    if co.id == id then return i, co end
  end
  return nil, nil
end

-- 模块三：初始化证券市场数据（在公司数据基础上派生，不修改公司财务）
-- 每家"上市公司"生成 40 日收盘价序列、开盘价、估值、涨跌幅、股民言论
ensureSecurities = function()
  local st = getStore()
  for _, co in ipairs(st.companies) do
    -- 公司上市模式：必然=全部活跃公司上市；随机=由 listingTick 每20年批次处理；经营=原经营条件
    local mode = st.settings.listing or 'operating'
    if mode == 'always' and co.status == 'active' then
      co.listed = true
    elseif co.listed == nil then
      if mode == 'random' then co.listed = false
      else co.listed = (co.seed % 2 == 1) end
    end
    if co.listed and co.status == 'active' then
      if not co.price or co.price <= 0 then
        local base = 40 + City.noise(co.seed, 13) * 180   -- 40 ~ 220
        co.price = math.floor(base * 100) / 100
      end
      co.shares = co.shares or 1000
      -- 40 日价格历史（收盘价）：以当前价为终点反向生成
      if not co.closes or #co.closes < 2 then
        co.closes = {}
        local p = co.price * (1 - 0.05)
        for k = 1, 40 do
          p = math.max(1, p * (1 + (City.noise(co.seed * 40 + k, 29) - 0.48) * 0.05))
          co.closes[k] = math.floor(p * 100) / 100
        end
        co.closes[40] = co.price
      end
      -- 开盘价 / 估值 / 涨跌幅
      co.openPrice = co.openPrice or math.floor(co.closes[#co.closes - 1] * 100) / 100
      co.valuation = co.valuation or math.floor(co.price * co.shares * 1.1)
      co.changePct = (co.price - co.openPrice) / math.max(co.openPrice, 1) * 100
      -- 股民言论种子
      if not st.chatter[co.id] then
        st.chatter[co.id] = {
          '量能不错，继续持有！',
          '感觉要回调了，先减仓观望',
          '基本面稳健，长期看好',
          '杠杆别开太高，注意风险',
          '今天开盘就冲，爽',
        }
      end
    end
  end
end

-- 上市模式：随机模式每 20 年随机放行一批未上市公司
local function listingTick(st)
  local mode = st.settings.listing or 'operating'
  if mode ~= 'random' then return end
  local year = math.floor(num(st.month) / 12)
  if year < num(st.settings.listingBatch) + 20 then return end
  st.settings.listingBatch = year
  local changed = 0
  for _, co in ipairs(st.companies) do
    if co.status == 'active' and not co.listed
       and City.noise(year * 0.73 + num(co.seed), 83) > 0.66 then
      co.listed = true
      co.price = math.floor((30 + City.noise(num(co.seed), 61) * 120) * 100) / 100
      co.shares = co.shares or 1000
      changed = changed + 1
    end
  end
  if changed > 0 then
    ensureSecurities()
    logEvent(st, string.format('随机上市批次：%d 家公司挂牌', changed))
  end
end

-- 公司建设：允许时，公司按行业沿道路建设对应建筑并绑定为子公司（每月最多一处）
local function constructionTick(st)
  if (st.settings.construction or 'deny') ~= 'allow' then return end
  if not (Builder and Builder.buildBuilding and Builder.isBuildingBuildable) then return end
  local roads = listRoadPoints()
  if #roads == 0 then return end
  local zones = scanZones()
  for _, co in ipairs(st.companies) do
    if co.status == 'active' and #(co.subsidiaries or {}) < 1 then
      local draft, btype = nil, nil
      if co.industry == '制造' or co.industry == '能源' or co.industry == '建筑' or co.industry == '农业' then
        draft, btype = zones.indDraft, '工业'
      elseif co.industry == '科技' then
        draft, btype = zones.comDraft, '办公'
      else
        draft, btype = zones.comDraft, '商业'
      end
      if draft then
        local placed = false
        local offsets = {{1,0},{-1,0},{0,1},{0,-1},{2,0},{-2,0},{0,2},{0,-2}}
        for ri = 1, #roads do
          local rp = roads[((ri * 7) % #roads) + 1]
          for _, off in ipairs(offsets) do
            local x, y = rp.x + off[1], rp.y + off[2]
            local okBuild = false
            pcall(function()
              okBuild = Builder.isBuildingBuildable(draft, x, y, true, true)
            end)
            if okBuild then
              local okPlace, res = pcall(Builder.buildBuilding, draft, x, y)
              if okPlace and res then
                co.subsidiaries = co.subsidiaries or {}
                co.subsidiaries[#co.subsidiaries + 1] = { x=x, y=y, type=btype }
                logEvent(st, string.format('%s 沿路建设%s子公司 (%d,%d)', co.name, btype, x, y))
                placed = true
                break
              end
            end
          end
          if placed then break end
        end
      end
      break   -- 每月只推进一处建设，避免性能问题
    end
  end
end

-- 取某公司的 K 线 bars
local function companyBars(co)
  return makeBars(co.closes or { co.price or 100 })
end

local companyDialog       = nil
local companyFilterFav    = false
local selectedCompanyId   = nil

local function openCompanyList()
  if companyDialog and companyDialog.content and companyDialog.content:isValid() then
    return
  end
  ensureCompanies()
  local st = getStore()

  local dlg = createDraggableWindow{
    icon      = Icon.SETTINGS,
    title     = '公司列表',
    width     = 772,
    height    = 510,
    closeable = true,
    pause     = false,
    onClose   = function() companyDialog = nil end,
  }
  companyDialog = dlg
  local c = dlg.content

  -- 标题 Label：HTML (140,56,300,32) -> (14,12,300,32)
  local title = c:addLabel{ x=14, y=12, width=300, height=32, text='公司列表' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 统计 Label：HTML (140,92,300,22) -> (14,48,300,22)
  local subtitle = c:addLabel{ x=14, y=48, width=300, height=22 }
  local function refreshSubtitle()
    subtitle:setText('共 ' .. #st.companies .. ' 家公司 · 存档于本市')
  end
  refreshSubtitle()

  -- 前向声明：列表重建函数（供下方新增/删除/收藏按钮的 onClick 引用）
  local rebuildCompanyRows

  -- 新增 Button：HTML (560,56,100,36) -> (434,12,100,36)
  c:addButton{
    x=434, y=12, width=100, height=36, text='＋ 新增',
    onClick = function()
      -- 公司诞生三条件（人口>0 / 市场需求>0 / 就业需求>0）缺一不可
      if not canCreateCompany(st) then
        Debug.toast('暂不能成立公司：需人口、市场需求、就业需求同时大于 0')
        return
      end
      local b = pickFreeBuilding(st)   -- 一家公司绑定一栋建筑
      if not b then
        Debug.toast('暂无空闲的商业/工业建筑可供绑定')
        return
      end
      st.companySeq = st.companySeq + 1
      local seed = st.companySeq
      local profitPct = (City.noise(seed * 0.33, 23) - 0.45) * 40
      st.companies[#st.companies + 1] = {
        id=string.format('co_%04d', seed),
        name='新公司 ' .. seed,
        industry=INDUSTRIES[(seed % #INDUSTRIES) + 1],
        owner=0,
        shareholders={ {name='创始人', pct=100} },
        staff=20, building={ x=b.x, y=b.y, type=b.type },
        finance={ revenue=10000, cost=math.floor(10000*(1-profitPct/100)),
                  profit=profitPct, equity=30000, debt=5000 },
        history={ profit={ [1]=profitPct } },
        favorite=false, relations={}, listed=false, price=0, shares=1000,
        status='active', seed=seed,
      }
      rebalanceStaff(st)   -- 新增公司后按人口重新配平全体员工
      rebuildCompanyRows()
    end,
  }

  -- 删除 Button：HTML (668,56,100,36) -> (542,12,100,36)
  c:addButton{
    x=542, y=12, width=100, height=36, text='－ 删除',
    onClick = function()
      if not selectedCompanyId then return end
      local idx = findCompany(selectedCompanyId)
      if idx then
        table.remove(st.companies, idx)
        selectedCompanyId = nil
        rebuildCompanyRows()
      end
    end,
  }

  -- 仅看收藏 Button：HTML (776,56,110,36) -> (650,12,110,36)
  c:addButton{
    x=650, y=12, width=110, height=36, text='★ 仅收藏',
    isPressed = function() return companyFilterFav end,
    onClick = function() companyFilterFav = not companyFilterFav; rebuildCompanyRows() end,
  }

  -- 公司 ListBox：HTML (140,118,744,360) -> (14,74,744,360)
  local list = c:addListBox{ x=14, y=74, width=744, height=360 }
  local rowRefs = {}

  -- 重建列表：逐行 delete 后重新 addCanvas（ListBox 无专用 clear/refresh）
  rebuildCompanyRows = function()
    for _, r in ipairs(rowRefs) do r:delete() end
    rowRefs = {}
    refreshSubtitle()
    for _, co in ipairs(st.companies) do
      if (not companyFilterFav) or co.favorite then
        local up = num(co.finance.profit) >= 0
        local profitColor = up and UP_COLOR or DOWN_COLOR
        local sign = up and '+' or ''
        local row = list:addCanvas{
          height = 46,
          onDraw = function(self, rx, ry, rw, rh)
            if co.id == selectedCompanyId then
              Drawing.setColor(232, 241, 255)
            else
              Drawing.setColor(255, 255, 255)
            end
            Drawing.drawRect(rx, ry, rw, rh)
            Drawing.setColor(238, 241, 244)
            Drawing.drawRect(rx, ry + rh - 1, rw, 1)
            Drawing.reset()
          end,
          onClick = function() selectedCompanyId = co.id end,
        }
        rowRefs[#rowRefs + 1] = row

        -- 收藏星标
        row:addButton{
          x=6, y=11, width=26, height=24,
          text = co.favorite and '★' or '☆',
          onClick = function(self)
            co.favorite = not co.favorite
            if companyFilterFav then rebuildCompanyRows()
            else self:setText(co.favorite and '★' or '☆') end
          end,
        }
        -- 公司名（破产加后缀）+ 员工子标题
        row:addLabel{ x=38, y=3, width=170, height=18, text=companyDisplayName(co) }
        local staffLbl = row:addLabel{ x=38, y=22, width=170, height=16,
                                       text=co.staff .. ' 名员工' }
        if Font and Font.SMALL then staffLbl:setFont(Font.SMALL) end
        -- 行业标签（Canvas 自绘底色 + 文字）
        row:addCanvas{
          x=216, y=13, width=56, height=20,
          onDraw = function(self, rx, ry, rw, rh)
            Drawing.setColor(232, 241, 251); Drawing.drawRect(rx, ry, rw, rh)
            Drawing.setColor(47, 111, 176); Drawing.drawText(co.industry, rx + 4, ry + 3)
            Drawing.reset()
          end,
        }
        -- 营收
        row:addLabel{ x=290, y=14, width=110, height=18,
                      text='¤ ' .. TheoTown.formatNumber(num(co.finance.revenue), false, true) }
        -- 利润率（Canvas 自绘，涨红跌绿）
        row:addCanvas{
          x=406, y=15, width=92, height=20,
          onDraw = function(self, rx, ry, rw, rh)
            Drawing.setColor(profitColor[1], profitColor[2], profitColor[3])
            Drawing.drawText(sign .. string.format('%.1f%%', num(co.finance.profit)), rx, ry + 2)
            Drawing.reset()
          end,
        }
        -- 迷你趋势线（复用函数）
        row:addCanvas{
          x=510, y=10, width=86, height=26,
          onDraw = function(self, rx, ry, rw, rh)
            drawSparkline(self, rx, ry, rw, rh, co.history.profit, profitColor)
          end,
        }
        -- 详情箭头：模块四详情页接入点
        row:addButton{
          x=606, y=11, width=30, height=24, text='›',
          onClick = function()
            selectedCompanyId = co.id
            openCompanyDetail(co.id)
          end,
        }
      end
    end
  end
  rebuildCompanyRows()

  -- 返回 Button：HTML (764,490,120,42) -> (638,446,120,42)
  c:addButton{
    x=638, y=446, width=120, height=42, text='返回',
    onClick = function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3d. 公司详情页
--     对话框尺寸 772 x 510；坐标相对 dialog.content（= HTML 坐标 - 126,44）
--     经营趋势 Canvas 复用 drawMultiLineChart；涨红跌绿
--------------------------------------------------------------------------------

local detailDialog = nil

-- 从公司历史利润率派生「营收/利润」两条共轴序列（供经营趋势图）
local function financeSeries(co)
  local profit = co.history and co.history.profit or {}
  local n = math.max(#profit, 2)
  local rev, prof = {}, {}
  local baseRev = num(co.finance.revenue)
  local basePct = num(co.finance.profit)
  for k = 1, n do
    local p = (profit[k] ~= nil) and num(profit[k]) or basePct
    prof[k] = p
    -- 营收以利润率波动做温和缩放，形成与利润不同的第二条曲线
    rev[k] = baseRev * (1 + (p - basePct) / 100)
  end
  return rev, prof
end

-- 打开「修改公司」子对话框：编辑名称 / 行业 / 员工数 / 营收，保存回 st.companies
local function openEditCompany(co, onSaved)
  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='修改公司', width=420, height=320,
    closeable=true, pause=false,
  }
  local c = dlg.content
  local title = c:addLabel{ x=14, y=12, width=300, height=30, text='修改公司资料' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  c:addLabel{ x=14, y=56, width=80, height=22, text='公司名称' }
  local tfName = c:addTextField{ x=104, y=52, width=290, height=24, text=co.name }
  c:addLabel{ x=14, y=96, width=80, height=22, text='所属行业' }
  local tfInd = c:addTextField{ x=104, y=92, width=290, height=24, text=co.industry }
  c:addLabel{ x=14, y=136, width=80, height=22, text='员工人数' }
  local tfStaff = c:addTextField{ x=104, y=132, width=290, height=24, text=tostring(co.staff) }
  c:addLabel{ x=14, y=176, width=80, height=22, text='营业收入' }
  local tfRev = c:addTextField{ x=104, y=172, width=290, height=24,
                                text=tostring(num(co.finance.revenue)) }

  c:addButton{
    x=104, y=232, width=140, height=40, text='保存',
    onClick = function()
      local nm = tfName:getText()
      if nm and nm ~= '' then co.name = nm end
      local ind = tfInd:getText()
      if ind and ind ~= '' then co.industry = ind end
      local sv = tonumber(tfStaff:getText())
      if sv then co.staff = math.max(0, math.floor(sv)) end
      local rv = tonumber(tfRev:getText())
      if rv then
        co.finance.revenue = math.max(0, rv)
        co.finance.cost = math.floor(rv * (1 - num(co.finance.profit) / 100))
        co.finance.equity = math.floor(rv * 3)
        co.finance.debt = math.floor(rv * 0.5)
      end
      local st = getStore()
      rebalanceStaff(st)   -- 手动改动后重新配平，仍以人口为准
      dlg.close()
      if onSaved then onSaved() end
    end,
  }
  c:addButton{
    x=254, y=232, width=140, height=40, text='取消',
    onClick = function() dlg.close() end,
  }
end

-- 公司融资对话框：用模拟资金池对公司注资，换取玩家持股比例
-- 玩法闭环：卖股回款→模拟资金→对公司融资→公司净资产增加、玩家持股上升
local function openFinanceDialog(co, onDone)
  local st = getStore()
  local dlg = createDraggableWindow{
    icon=Icon.MONEY or Icon.CITY, title='公司融资', width=440, height=330,
    closeable=true, pause=false,
  }
  local c = dlg.content
  local title = c:addLabel{ x=14, y=12, width=400, height=30, text='用模拟资金对公司注资' }
  if Font and Font.BIG then title:setFont(Font.BIG) end
  c:addLabel{ x=14, y=50, width=412, height=22,
              text='目标公司：' .. companyDisplayName(co) }
  c:addLabel{ x=14, y=80, width=412, height=22,
              text='可用模拟资金 ¤ ' .. TheoTown.formatNumber(num(st.simCash), false, true) }
  c:addLabel{ x=14, y=112, width=412, height=22, text='融资金额（¤）' }
  local tfAmt = c:addTextField{ x=14, y=140, width=412, height=28,
                                text=tostring(math.floor(num(st.simCash))) }
  local hint = c:addLabel{ x=14, y=176, width=412, height=40, text='' }
  c:addButton{
    x=14, y=262, width=190, height=40, text='确认融资',
    onClick = function()
      local amt = tonumber(tfAmt:getText())
      if not amt or amt <= 0 then hint:setText('请输入大于 0 的金额'); return end
      amt = math.floor(amt)
      if amt > num(st.simCash) then
        hint:setText('模拟资金不足：可用 ¤ ' .. TheoTown.formatNumber(num(st.simCash), false, true))
        return
      end
      -- 扣减模拟资金，注入公司净资产
      st.simCash = num(st.simCash) - amt
      co.finance.equity = num(co.finance.equity) + amt
      -- 玩家持股：按融资额折算新增股份，并更新股东结构
      local price = math.max(1, num(co.price))
      local newShares = math.floor(amt / price)
      local port = st.portfolio[co.id] or { shares=0, avgPrice=0, leverage=1 }
      local oldShares = num(port.shares)
      port.shares = oldShares + newShares
      port.avgPrice = (num(port.avgPrice) * oldShares + price * newShares) / math.max(port.shares, 1)
      st.portfolio[co.id] = port
      -- 股东结构：把玩家占比提升（公众/创始人相应稀释）
      local holderFound = false
      for _, sh in ipairs(co.shareholders or {}) do
        if sh.name == '玩家' then
          sh.pct = clamp(num(sh.pct) + 5, 0, 100); holderFound = true
        end
      end
      if not holderFound then
        co.shareholders = co.shareholders or {}
        co.shareholders[#co.shareholders + 1] = { name='玩家', pct=5 }
      end
      for _, sh in ipairs(co.shareholders) do
        if sh.name == '公众' or sh.name == '创始人' then
          sh.pct = math.max(0, num(sh.pct) - 2)
        end
      end
      logEvent(st, string.format('对 %s 融资 ¤ %s，获 %d 股，净资产增至 ¤ %s',
        companyDisplayName(co), TheoTown.formatNumber(amt, false, true),
        newShares, TheoTown.formatNumber(num(co.finance.equity), false, true)))
      Debug.toast(string.format('融资成功：投入 ¤ %s，获 %d 股',
        TheoTown.formatNumber(amt, false, true), newShares))
      dlg.close()
      if onDone then onDone() end
    end,
  }
  c:addButton{
    x=236, y=262, width=190, height=40, text='取消',
    onClick = function() dlg.close() end,
  }
end

-- 建筑选择器：列出地图上所有建筑，供公司修改定位建筑（不限区域类型）
local buildingPickerDialog = nil
local function openBuildingPicker(co, onPicked)
  if buildingPickerDialog and buildingPickerDialog.content and buildingPickerDialog.content:isValid() then return end
  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='选择定位建筑', width=520, height=460,
    closeable=true, pause=false, onClose=function() buildingPickerDialog=nil end,
  }
  buildingPickerDialog = dlg
  local c = dlg.content

  c:addLabel{ x=14, y=12, width=480, height=28, text='选择定位建筑（不限区域类型）' }
  local list = c:addListBox{ x=14, y=62, width=492, height=326 }

  local count = 0
  if City.countBuildings then
    local ok, n = pcall(City.countBuildings)
    if ok and type(n) == 'number' then count = n end
  end

  local rowCount = 0
  for i = 1, count do
    local ok, x, y = pcall(City.getBuilding, i)
    if ok and type(x) == 'number' and type(y) == 'number' then
      local btype = '建筑'
      local d = Tile and Tile.getBuildingDraft and Tile.getBuildingDraft(x, y)
      if d then
        local okId, got = pcall(function() return d.id end)
        if okId and type(got) == 'string' and got ~= '' then btype = got end
      end
      local bx, by = x, y
      local row = list:addCanvas{
        height=30,
        onClick = function()
          onPicked(bx, by, btype)
          dlg.close()
        end,
      }
      row:addLabel{ x=8, y=5, width=110, height=20, text='(' .. bx .. ',' .. by .. ')' }
      row:addLabel{ x=126, y=5, width=350, height=20, text=btype }
      rowCount = rowCount + 1
    end
  end
  if rowCount == 0 then
    local row = list:addCanvas{ height=30 }
    row:addLabel{ x=8, y=5, width=400, height=20, text='当前城市没有可选建筑' }
  end

  c:addButton{ x=388, y=400, width=118, height=34, text='返回',
               onClick=function() dlg.close() end }
end

openCompanyDetail = function(id)
  if detailDialog and detailDialog.content and detailDialog.content:isValid() then return end
  local _, co = findCompany(id)
  if not co then Debug.toast('公司不存在'); return end

  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='公司详情', width=772, height=510,
    closeable=true, pause=false, onClose=function() detailDialog=nil end,
  }
  detailDialog = dlg
  local c = dlg.content

  -- 公司名 Title（破产加后缀）：HTML (140,56,320,32) -> (14,12,320,32)
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text=companyDisplayName(co) }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 副标题：HTML (140,92,420,22) -> (14,48,420,22)
  local ownerTxt = (co.owner == 0) and '玩家' or ((co.owner == 1) and 'AI' or '国有')
  local statusTxt = (co.status == 'active') and '营业中'
                    or ((co.status == 'bankrupt') and '破产' or '已收购')
  c:addLabel{
    x=14, y=48, width=420, height=22,
    text=co.industry .. ' · ' .. ownerTxt .. ' · ' .. statusTxt .. ' · 员工 ' .. co.staff,
  }
  -- 融资 Button：用模拟资金池对公司注资（卖股回款→融资的资金闭环）
  c:addButton{
    x=560, y=46, width=198, height=28, text='▣ 融资（模拟资金）',
    onClick = function()
      openFinanceDialog(co, function()
        local old = detailDialog
        detailDialog = nil
        if old then old.close() end
        openCompanyDetail(id)
      end)
    end,
  }

  -- 经营数值 Panel：HTML (140,124,744,96) -> (14,80,744,96)
  -- 3 列 × 2 行，每格 244×45，列距 6，行距 6
  local f = co.finance
  local kpis = {
    { k='营业收入', v='¤ ' .. TheoTown.formatNumber(num(f.revenue), false, true) },
    { k='营业成本', v='¤ ' .. TheoTown.formatNumber(num(f.cost), false, true) },
    { k='净利润率', v=(num(f.profit)>=0 and '+' or '') .. string.format('%.1f%%', num(f.profit)) },
    { k='净资产',   v='¤ ' .. TheoTown.formatNumber(num(f.equity), false, true) },
    { k='负债',     v='¤ ' .. TheoTown.formatNumber(num(f.debt), false, true) },
    { k='员工人数', v=tostring(co.staff) .. ' 人' },
  }
  for idx, kp in ipairs(kpis) do
    local col = (idx - 1) % 3
    local rowi = math.floor((idx - 1) / 3)
    local kx = 14 + col * 250
    local ky = 80 + rowi * 51
    c:addLabel{ x=kx, y=ky, width=140, height=16, text=kp.k }
    if Font and Font.SMALL then
      -- 键名使用小字由 addLabel 默认即可，避免额外依赖
    end
    c:addLabel{ x=kx, y=ky+20, width=240, height=22, text=kp.v }
  end

  -- 经营趋势 Canvas：HTML (143,241,470,230) -> (17,197,470,230)
  c:addCanvas{
    x=17, y=197, width=470, height=230,
    onDraw = function(self, rx, ry, rw, rh)
      local rev, prof = financeSeries(co)
      local up = num(co.finance.profit) >= 0
      local pColor = up and UP_COLOR or DOWN_COLOR
      local lines = {
        { data=rev,  color={47,111,176}, on=true },   -- 营收：蓝
        { data=prof, color=pColor,       on=true },   -- 利润：涨红跌绿
      }
      drawMultiLineChart(rx, ry, rw, rh, lines, {'','近16个月',''})
    end,
  }

  -- 股东结构 Panel：HTML (621,241,262,230) -> (495,197,262,230)
  local holders = co.shareholders or {}
  local shY = 205
  c:addLabel{ x=503, y=shY, width=240, height=20, text='股东结构' }
  for j, sh in ipairs(holders) do
    local ly = shY + 24 + (j - 1) * 44
    c:addLabel{ x=503, y=ly, width=140, height=16, text=tostring(sh.name) }
    c:addLabel{ x=650, y=ly, width=98, height=16, text=tostring(sh.pct) .. '%' }
    local pct = clamp(num(sh.pct) / 100, 0, 1)
    local barColor = (j == 1) and {47,111,176} or {224,138,46}
    c:addCanvas{
      x=503, y=ly+18, width=240, height=10,
      onDraw = function(self, rx, ry, rw, rh)
        Drawing.setColor(237, 240, 243); Drawing.drawRect(rx, ry, rw, rh)
        Drawing.setColor(barColor[1], barColor[2], barColor[3])
        Drawing.drawRect(rx, ry, rw * pct, rh)
        Drawing.reset()
      end,
    }
  end
  -- 元信息
  local listedTxt = co.listed and '是' or '否'
  local priceTxt = co.listed and string.format('%.2f', num(co.price)) or '—'
  local bldTxt = co.building and (co.building.x .. ',' .. co.building.y) or '未关联'
  local metaY = shY + 24 + #holders * 44 + 4
  c:addLabel{ x=503, y=metaY,      width=246, height=16,
              text='行业：'..co.industry..'  持有：'..ownerTxt }
  c:addLabel{ x=503, y=metaY+20,   width=246, height=16,
              text='上市：'..listedTxt..'  股价：'..priceTxt }
  c:addLabel{ x=503, y=metaY+40,   width=246, height=16, text='关联建筑：'..bldTxt }

  -- 修改公司 Button：与关系网络同一行（第 -3 条）
  c:addButton{
    x=14, y=434, width=150, height=40, text='✎ 修改公司',
    onClick = function()
      openEditCompany(co, function()
        -- 关闭旧详情页后重开，以刷新数值（close 会触发 onClose 置空）
        local old = detailDialog
        detailDialog = nil
        if old then old.close() end
        openCompanyDetail(id)
      end)
    end,
  }

  -- 关系网络 Button：详情页底部，以本公司为中心展开（第 -3 条）
  c:addButton{
    x=170, y=434, width=150, height=40, text='◉ 关系网络',
    onClick = function()
      dlg.close()
      openNetworkPage(id)
    end,
  }

  -- 定位到建筑 Button
  c:addButton{
    x=326, y=434, width=180, height=40, text='⌖ 定位到建筑',
    onClick = function()
      if co.building and co.building.x and co.building.y then
        City.setView(co.building.x, co.building.y)
        dlg.close()
      else
        Debug.toast('该公司尚未关联建筑')
      end
    end,
  }

  -- 修改定位建筑 Button：不限区域类型，可改绑地图上任意建筑
  c:addButton{
    x=506, y=434, width=124, height=40, text='⚒ 修改建筑',
    onClick = function()
      openBuildingPicker(co, function(bx, by, btype)
        local st = getStore()
        for _, other in ipairs(st.companies) do
          if other ~= co and other.building
             and other.building.x == bx and other.building.y == by then
            Debug.toast('该建筑已绑定给其他公司')
            return
          end
        end
        co.building = { x=bx, y=by, type=btype }
        logEvent(st, string.format('%s 定位建筑改为 (%d,%d)', companyDisplayName(co), bx, by))
        local old = detailDialog
        detailDialog = nil
        if old then old.close() end
        openCompanyDetail(id)
      end)
    end,
  }

  -- 返回 Button：HTML (764,478,120,40) -> (638,434,120,40)
  c:addButton{
    x=638, y=434, width=120, height=40, text='返回',
    onClick = function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3e. 公司关系网络页
--     对话框尺寸 772 x 510；坐标相对 dialog.content（= HTML 坐标 - 126,44）
--     球状拓扑：以当前公司为中心，Canvas 自绘 3D 径向投影 + 触摸旋转
--     旋转机制：canvas onUpdate 每帧轮询 getTouchPoint() 的 speedX/speedY
--------------------------------------------------------------------------------

local networkDialog = nil

-- 关系网络的中心公司：优先取列表页选中项，否则取第一家公司
local function centerCompanyId()
  local st = getStore()
  if selectedCompanyId then
    local idx = findCompany(selectedCompanyId)
    if idx then return selectedCompanyId end
  end
  if #st.companies > 0 then return st.companies[1].id end
  return nil
end

local REL_COLORS = {
  {224,138, 46},   -- 1 持股
  { 47,111,176},   -- 2 交易
  {139, 92,246},   -- 3 借贷
  { 31,138, 72},   -- 4 同行业
}
local REL_NAMES = { '中心', '持股', '交易', '借贷', '同行业' }

-- 构建以 centerId 为中心的关系图数据：节点 + 连线
-- 关系类型按公司 owner / industry 派生（模内模拟，不依赖不存在的"关系查询"API）
local function buildNetwork(centerId)
  local st = getStore()
  local nodes, links = {}, {}
  local centerIdx, centerCo = findCompany(centerId)
  if not centerCo then return nodes, links, nil end

  local n = #st.companies
  -- 轻量级径向布局：节点均匀分布在球面上（黄金角螺旋）
  local golden = math.pi * (3 - math.sqrt(5))
  local placed = 0
  for i, co in ipairs(st.companies) do
    if co.status == 'active' then
      placed = placed + 1
      local isCenter = (co.id == centerId)
      local t, phi, r
      if isCenter then
        t, phi, r = 0, 0, 0
      else
        t = placed / math.max(n, 1)
        phi = golden * placed
        r = 1
      end
      -- 球面坐标转笛卡尔
      local cosT = math.cos(math.acos(1 - 2 * t))
      local sinT = math.sqrt(math.max(0, 1 - cosT * cosT))
      local nx = r * sinT * math.cos(phi)
      local ny = r * cosT
      local nz = r * sinT * math.sin(phi)
      local rev = num(co.finance.revenue)
      local size = 8 + clamp(math.floor(rev / 40000), 0, 14)  -- 体量→节点半径
      nodes[#nodes + 1] = {
        id = co.id, name = companyDisplayName(co), industry = co.industry,
        x = nx, y = ny, z = nz, size = size,
        group = isCenter and 1 or (1 + ((i * 3) % 4) + 1),  -- 1=中心, 2..5=关系类型
        isCenter = isCenter,
      }
    end
  end

  -- 连线：每个非中心节点连到中心；部分节点之间按行业相同再连一条
  local centerNodeIndex = 0
  for k, nd in ipairs(nodes) do if nd.isCenter then centerNodeIndex = k end end
  for k, nd in ipairs(nodes) do
    if not nd.isCenter and centerNodeIndex > 0 then
      links[#links + 1] = { a=centerNodeIndex, b=k, group=nd.group }
    end
  end
  -- 同行业相互连接（轻量关系网）
  for a = 1, #nodes do
    for b = a + 1, #nodes do
      if nodes[a].industry == nodes[b].industry and not nodes[a].isCenter and not nodes[b].isCenter then
        links[#links + 1] = { a=a, b=b, group=4 }
      end
    end
  end
  return nodes, links, centerCo
end

-- 3D 旋转投影：把球面节点投到 2D，返回按 z 排序的投影点
local function projectNetwork(nodes, rotX, rotY, ox, oy, radius)
  local projected = {}
  for _, nd in ipairs(nodes) do
    -- 绕 Y 轴
    local x1 = nd.x * math.cos(rotY) - nd.z * math.sin(rotY)
    local z1 = nd.x * math.sin(rotY) + nd.z * math.cos(rotY)
    -- 绕 X 轴
    local y1 = nd.y * math.cos(rotX) - z1 * math.sin(rotX)
    local z2 = nd.y * math.sin(rotX) + z1 * math.cos(rotX)
    projected[#projected + 1] = {
      sx = ox + x1 * radius,
      sy = oy + y1 * radius,
      depth = z2,
      node = nd,
    }
  end
  table.sort(projected, function(a, b) return a.depth < b.depth end)
  return projected
end

local function drawNetwork(rx, ry, rw, rh, nodes, links, rotX, rotY, zoomIdx)
  Drawing.setClipping(rx, ry, rw, rh)
  Drawing.setColor(255, 255, 255)
  Drawing.drawRect(rx, ry, rw, rh)
  local ox, oy = rx + rw / 2, ry + rh / 2
  local radius = math.min(rw, rh) * 0.36 * ZOOM_LEVELS[zoomIdx or 1]
  local proj = projectNetwork(nodes, rotX, rotY, ox, oy, radius)

  -- 连线（按深度调灰度）
  for _, ln in ipairs(links) do
    local pa, pb = proj[ln.a], proj[ln.b]
    if pa and pb then
      local depth = (pa.depth + pb.depth) / 2
      local shade = math.floor(150 + 60 * (depth + 1) / 2)
      Drawing.setColor(shade, shade + 4, shade + 10)
      Drawing.drawLine(pa.sx, pa.sy, pb.sx, pb.sy, 1)
    end
  end

  -- 节点（近大远小）
  for _, p in ipairs(proj) do
    local nd = p.node
    local rad = nd.size * (1 + 0.12 * p.depth)
    local col = nd.isCenter and {224,138,46} or REL_COLORS[(nd.group - 1) % #REL_COLORS + 1]
    Drawing.setColor(255, 255, 255)
    Drawing.drawCircle(p.sx - rad - 1, p.sy - rad - 1, rad*2 + 2, rad*2 + 2, 1)  -- 白色描边
    Drawing.setColor(col[1], col[2], col[3])
    Drawing.drawCircle(p.sx - rad, p.sy - rad, rad * 2, rad * 2, 1)                -- 实心圆节点
    Drawing.setColor(35, 48, 61)
    Drawing.drawText(nd.name, p.sx - #nd.name * 3, p.sy + rad + 4)
  end
  Drawing.resetClipping()
  Drawing.reset()
  return proj
end

openNetworkPage = function(centerId)
  if networkDialog and networkDialog.content and networkDialog.content:isValid() then return end
  local nodes, links, centerCo = buildNetwork(centerId)
  if not centerCo then Debug.toast('请先选择一家公司'); return end

  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='公司关系网络', width=772, height=510,
    closeable=true, pause=false, onClose=function() networkDialog=nil end,
  }
  networkDialog = dlg
  local c = dlg.content

  -- 标题 Label：HTML (140,56,320,32) -> (14,12,320,32)
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text='公司关系网络' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 副标题：HTML (140,92,420,22) -> (14,48,420,22)
  c:addLabel{ x=14, y=48, width=420, height=22,
              text='中心：'..companyDisplayName(centerCo)..' · '..#nodes..' 家关联公司 · 拖动旋转 / 双按钮缩放' }

  -- 旋转/缩放状态（闭包内共享）；第 -5 条：网络可缩放
  local rotX, rotY = -0.2, 0.4
  local netZoom = 1
  local netCanvas

  -- 关系网络 Canvas：HTML (140,124,560,354) -> (14,80,560,354)
  netCanvas = c:addCanvas{
    x=14, y=80, width=560, height=354,
    onDraw = function(self, rx, ry, rw, rh)
      drawNetwork(rx, ry, rw, rh, nodes, links, rotX, rotY, netZoom)
    end,
    onUpdate = function(self)
      -- 每帧轮询触点：用 speedX/speedY 更新旋转角
      local x, y, firstX, firstY, speedX, speedY = self:getTouchPoint()
      if x ~= nil then
        rotY = rotY + num(speedX) * 0.01
        rotX = clamp(rotX + num(speedY) * 0.01, -1.2, 1.2)
      end
    end,
    onClick = function(self)
      -- 点击节点：投影后找最近的节点打开详情
      local x, y = self:getTouchPoint()
      if not x then return end
      local ax, ay = self:getAbsoluteX(), self:getAbsoluteY()
      local proj = projectNetwork(nodes, rotX, rotY,
                     ax + 560/2, ay + 354/2, math.min(560,354)*0.36*ZOOM_LEVELS[netZoom])
      local best, bestD = nil, 900
      for _, p in ipairs(proj) do
        local d = (p.sx - x)^2 + (p.sy - y)^2
        if d < bestD then best, bestD = p, d end
      end
      if best and best.node and best.node.id then
        local targetId = best.node.id
        dlg.close()
        openCompanyDetail(targetId)
      end
    end,
  }

  -- 图例 Panel：HTML (712,124,172,354) -> (586,80,172,354)
  c:addLabel{ x=586, y=84, width=172, height=22, text='关系图例' }
  for j = 1, 5 do
    local ly = 112 + (j - 1) * 30
    local col = (j == 1) and {224,138,46} or REL_COLORS[(j - 1) % #REL_COLORS + 1]
    c:addCanvas{
      x=590, y=ly+4, width=12, height=12,
      onDraw = function(self, rx, ry, rw, rh)
        Drawing.setColor(col[1], col[2], col[3]); Drawing.drawRect(rx, ry, rw, rh)
        Drawing.reset()
      end,
    }
    c:addLabel{ x=608, y=ly, width=140, height=20, text=REL_NAMES[j] }
  end
  c:addLabel{ x=586, y=280, width=172, height=60,
              text='节点大小＝公司体量\n颜色＝关系类型\n中心为当前公司' }

  -- 缩放控制（第 -5 条）：－ / ＋ / 倍率
  local netZoomLbl = c:addLabel{ x=150, y=452, width=80, height=30,
                                 text='×' .. ZOOM_LEVELS[netZoom] }
  c:addButton{ x=14, y=446, width=44, height=40, text='－',
    onClick=function() netZoom=zoomClamp(netZoom-1); netZoomLbl:setText('×'..ZOOM_LEVELS[netZoom]) end }
  c:addButton{ x=62, y=446, width=44, height=40, text='＋',
    onClick=function() netZoom=zoomClamp(netZoom+1); netZoomLbl:setText('×'..ZOOM_LEVELS[netZoom]) end }

  -- 重置视角 Button：同时重置旋转与缩放
  c:addButton{
    x=236, y=446, width=140, height=40, text='↺ 重置视角',
    onClick = function() rotX, rotY = -0.2, 0.4; netZoom=1; netZoomLbl:setText('×'..ZOOM_LEVELS[netZoom]) end,
  }

  -- 返回 Button：HTML (764,490,120,40) -> (638,446,120,40)
  c:addButton{
    x=638, y=446, width=120, height=40, text='返回',
    onClick = function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3e. 股民言论：独立 JSON 存储 + 涨跌分档判定 + 弹幕/评论双模式
--     言论库存于 TheoTown.getFileStorage()['ttEconChatterJson']（独立 JSON 文件槽），
--     与存档数据 st.chatter（仅作显示缓存）分离；输出档位由当前股票涨跌幅决定。
--     沙箱无原生写文件 API，因此以全局文件存储槽承载独立 JSON，并可通过控制台
--     命令 / 导出页把 JSON 文本复制到外部另存为独立 .json 文件。
--------------------------------------------------------------------------------

local CHATTER_SLOT = 'ttEconChatterJson'

-- 内置默认言论库：大涨档含「赢麻了」等典型言论
local DEFAULT_RULES = {
  rally = {
    '赢麻了！满仓就是爽！',
    '涨停！主力太猛了',
    '这波起飞，赚到手软',
    '大股东都要笑醒了',
    '跟着庄家喝汤，舒服',
  },
  up = {
    '量能不错，继续持有！',
    '慢牛格局，逢低加仓',
    '基本面稳健，长期看好',
    '今天开盘就冲，爽',
    '重心上移，拿住别动',
  },
  flat = {
    '横盘整理，先观望',
    '震荡市，别乱动',
    '量能萎缩，等方向',
    '不涨不跌，睡一觉',
    '主力在洗盘吧',
  },
  down = {
    '感觉要回调了，先减仓观望',
    '破位了，止损吧',
    '主力出货，快跑',
    '阴跌不止，难受',
    '反弹无力，减仓',
  },
  crash = {
    '跌麻了……',
    '天台见，心态崩了',
    '割肉离场，太伤了',
    '这波直接腰斩',
    '砸盘凶猛，跑都跑不掉',
  },
}

-- 弹幕配色沿用中国习惯：涨红跌绿
local CHATTER_COLORS = {
  rally = {210, 59, 59},
  up    = {232,120,110},
  flat  = {154,166,177},
  down  = {110,180,140},
  crash = { 46,158, 91},
}

-- 涨跌幅 → 言论档位：大涨≥+5%、上涨>+0.5%、平盘、下跌<-0.5%、大跌≤-5%
local function chatterBand(chg)
  chg = num(chg)
  if chg >= 5 then return 'rally' end
  if chg > 0.5 then return 'up' end
  if chg >= -0.5 then return 'flat' end
  if chg > -5 then return 'down' end
  return 'crash'
end

-- 读取独立 JSON 槽；解析失败或字段缺失时回退内置默认库
local function loadChatterStore()
  local st = getStore()
  local fallbackMode = (st.market and st.market.chatterMode == 'barrage') and 'barrage' or 'comment'
  local ok, fs = pcall(TheoTown.getFileStorage)
  if ok and type(fs) == 'table' and type(fs[CHATTER_SLOT]) == 'string' then
    local data = jsonDecode(fs[CHATTER_SLOT])
    if type(data) == 'table' and type(data.rules) == 'table' then
      local rules = {}
      for band, pool in pairs(DEFAULT_RULES) do
        local saved = data.rules[band]
        if type(saved) == 'table' and #saved > 0 then
          rules[band] = saved
        else
          rules[band] = pool
        end
      end
      local mode = (data.mode == 'barrage' or data.mode == 'comment') and data.mode or fallbackMode
      return { mode = mode, rules = rules }
    end
  end
  local rules = {}
  for band, pool in pairs(DEFAULT_RULES) do rules[band] = pool end
  return { mode = fallbackMode, rules = rules }
end

-- 写回独立 JSON 槽；返回 JSON 字符串（可复制另存为独立 .json 文件）
local function saveChatterStore(data)
  local payload = {
    format = 'ttEconChatter',
    version = 1,
    mode = (data.mode == 'barrage') and 'barrage' or 'comment',
    rules = data.rules,
  }
  local json = jsonEncode(payload)
  if TheoTown.getFileStorage then
    local ok, fs = pcall(TheoTown.getFileStorage)
    if ok and type(fs) == 'table' then fs[CHATTER_SLOT] = json end
  end
  return json
end

-- 按当前涨跌幅生成言论，写入存档缓存供详情页显示
local function refreshChatter(co)
  if not co then return {} end
  local st = getStore()
  local band = chatterBand(co.changePct)
  local store = loadChatterStore()
  local pool = store.rules[band] or DEFAULT_RULES[band]
  local list = {}
  local seed = num(co.seed) + num(st.month) * 7
  for i = 1, 6 do
    local r = num(City.noise(seed + i * 13, 47))
    local idx = (math.floor(r * #pool) % #pool) + 1
    list[i] = { text = tostring(pool[idx]), band = band }
  end
  st.chatter[co.id] = list
  return list
end

--------------------------------------------------------------------------------
-- 3f. 证券市场：列表页 / 个股详情页 / 交易设置
--     对话框 772 x 510；坐标相对 dialog.content（= HTML 坐标 - 126,44）
--     涨跌配色遵循中国习惯：涨红跌绿
--------------------------------------------------------------------------------

local marketDialog  = nil
local stockDialog   = nil
local settingsDialog = nil
local selectedStockId = nil

-- 前向声明
local openStockDetail
local openMarketSettings

local function listedCompanies()
  local st = getStore()
  local out = {}
  for _, co in ipairs(st.companies) do
    if co.listed then out[#out + 1] = co end
  end
  return out
end

-- 证券列表页
local function openMarketList()
  if marketDialog and marketDialog.content and marketDialog.content:isValid() then return end
  ensureSecurities()
  local st = getStore()

  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='证券市场', width=772, height=510,
    closeable=true, pause=false, onClose=function() marketDialog=nil end,
  }
  marketDialog = dlg
  local c = dlg.content

  -- 标题：HTML (140,56) -> (14,12)
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text='证券市场' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 副标题：HTML (140,92) -> (14,48)
  c:addLabel{ x=14, y=48, width=430, height=22,
              text='模拟模式 · 涨跌幅限制 ±' .. st.market.limitUp .. '% · 最大杠杆 ' .. st.market.maxLeverage .. '×' }
  -- 模拟资金池余额（启动资金 + 卖出回款 - 买入扣款 - 融资，可用于公司融资）
  c:addLabel{ x=450, y=48, width=300, height=22,
              text='模拟资金 ¤ ' .. TheoTown.formatNumber(num(st.simCash), false, true) }

  -- 证券列表 ListBox：HTML (140,124,744,326) -> (14,80,744,326)
  local list = c:addListBox{ x=14, y=80, width=744, height=326 }
  local rowRefs = {}
  local rebuildRows
  rebuildRows = function()
    for _, r in ipairs(rowRefs) do r:delete() end
    rowRefs = {}
    local listed = listedCompanies()
    for _, co in ipairs(listed) do
      local up = num(co.changePct) >= 0
      local pColor = up and UP_COLOR or DOWN_COLOR
      local sign = up and '▲ +' or '▼ '
      local row = list:addCanvas{
        height=44,
        onDraw = function(self, rx, ry, rw, rh)
          if co.id == selectedStockId then
            Drawing.setColor(232, 241, 255)
          else
            Drawing.setColor(255, 255, 255)
          end
          Drawing.drawRect(rx, ry, rw, rh)
          Drawing.setColor(238, 241, 244)
          Drawing.drawRect(rx, ry + rh - 1, rw, 1)
          Drawing.reset()
        end,
        onClick = function() selectedStockId = co.id end,
      }
      rowRefs[#rowRefs + 1] = row
      -- 代码
      local codeLbl = row:addLabel{ x=10, y=13, width=70, height=20, text=co.id }
      if Font and Font.SMALL then codeLbl:setFont(Font.SMALL) end
      -- 名称（破产加后缀）
      row:addLabel{ x=82, y=11, width=110, height=22, text=companyDisplayName(co) }
      -- 估值
      row:addLabel{ x=300, y=11, width=120, height=22,
                    text='估 ¤ ' .. TheoTown.formatNumber(num(co.valuation), false, true) }
      -- 股价
      row:addLabel{ x=430, y=11, width=100, height=22,
                    text='¤ ' .. string.format('%.2f', num(co.price)) }
      -- 涨跌幅（Canvas 自绘，涨红跌绿）
      row:addCanvas{
        x=560, y=13, width=100, height=20,
        onDraw = function(self, rx, ry, rw, rh)
          Drawing.setColor(pColor[1], pColor[2], pColor[3])
          Drawing.drawText(sign .. string.format('%.2f%%', num(co.changePct)), rx, ry)
          Drawing.reset()
        end,
      }
      -- 走势线
      row:addCanvas{
        x=660, y=9, width=74, height=24,
        onDraw = function(self, rx, ry, rw, rh)
          drawSparkline(self, rx, ry, rw, rh, co.closes, pColor)
        end,
      }
      -- 详情箭头
      row:addButton{
        x=720, y=10, width=22, height=24, text='›',
        onClick = function()
          selectedStockId = co.id
          dlg.close()
          openStockDetail(co.id)
        end,
      }
    end
  end
  rebuildRows()

  -- 设置按钮：HTML (140,462,140,40) -> (14,418,140,40)
  c:addButton{
    x=14, y=418, width=140, height=40, text='⚙ 交易设置',
    onClick = function() openMarketSettings() end,
  }
  -- 返回按钮：HTML (764,462,120,40) -> (638,418,120,40)
  c:addButton{
    x=638, y=418, width=120, height=40, text='返回',
    onClick = function() dlg.close() end,
  }
end

-- 交易设置对话框
openMarketSettings = function()
  if settingsDialog and settingsDialog.content and settingsDialog.content:isValid() then return end
  local st = getStore()
  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='交易设置', width=772, height=510,
    closeable=true, pause=false, onClose=function() settingsDialog=nil end,
  }
  settingsDialog = dlg
  local c = dlg.content

  -- 标题
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text='交易设置' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 设置项 Panel：HTML (140,112,560,300) -> (14,68,560,300)
  c:addLabel{ x=14, y=68, width=160, height=24, text='开盘时间' }
  local tfOpen = c:addTextField{ x=180, y=64, width=180, height=26, text=st.market.openTime }
  c:addLabel{ x=14, y=108, width=160, height=24, text='收盘时间' }
  local tfClose = c:addTextField{ x=180, y=104, width=180, height=26, text=st.market.closeTime }
  c:addLabel{ x=14, y=148, width=160, height=24, text='涨停幅度 (%)' }
  local tfUp = c:addTextField{ x=180, y=144, width=180, height=26, text=tostring(st.market.limitUp) }
  c:addLabel{ x=14, y=188, width=160, height=24, text='跌停幅度 (%)' }
  local tfDown = c:addTextField{ x=180, y=184, width=180, height=26, text=tostring(st.market.limitDown) }
  c:addLabel{ x=14, y=228, width=160, height=24, text='最大杠杆倍率' }
  local tfLev = c:addTextField{ x=180, y=224, width=180, height=26, text=tostring(st.market.maxLeverage) }

  -- 股民言论模式：评论式（列表） / 弹幕式（滚动），与独立 JSON 槽双向同步
  c:addLabel{ x=14, y=268, width=160, height=24, text='股民言论模式' }
  local modeLbl = c:addLabel{ x=180, y=268, width=180, height=24,
                              text=(st.market.chatterMode == 'barrage') and '弹幕式' or '评论式' }
  local function setChatterMode(mode)
    st.market.chatterMode = mode
    modeLbl:setText((mode == 'barrage') and '弹幕式' or '评论式')
    local store = loadChatterStore()
    store.mode = mode
    saveChatterStore(store)
    Debug.toast('股民言论已切换为' .. ((mode == 'barrage') and '弹幕式' or '评论式'))
  end
  c:addButton{ x=372, y=264, width=80, height=28, text='评论式',
               onClick=function() setChatterMode('comment') end }
  c:addButton{ x=462, y=264, width=80, height=28, text='弹幕式',
               onClick=function() setChatterMode('barrage') end }
  c:addLabel{ x=14, y=302, width=620, height=24,
              text='言论按实时涨跌分档输出：大涨出现「赢麻了」；言论库与模式存于独立 JSON 文件槽。' }

  -- 保存：HTML (140,440,140,40) -> (14,396,140,40)
  c:addButton{
    x=14, y=396, width=140, height=40, text='保存',
    onClick = function()
      local ot = tfOpen:getText(); if ot and ot ~= '' then st.market.openTime = ot end
      local ct = tfClose:getText(); if ct and ct ~= '' then st.market.closeTime = ct end
      local u = tonumber(tfUp:getText()); if u then st.market.limitUp = clamp(u, 1, 100) end
      local d = tonumber(tfDown:getText()); if d then st.market.limitDown = clamp(d, 1, 100) end
      local lv = tonumber(tfLev:getText()); if lv then st.market.maxLeverage = clamp(math.floor(lv), 1, 20) end
      local store = loadChatterStore()
      store.mode = st.market.chatterMode
      saveChatterStore(store)
      Debug.toast('交易设置已保存')
      dlg.close()
    end,
  }
  -- 返回：HTML (560,440,140,40) -> (434,396,140,40)
  c:addButton{
    x=434, y=396, width=140, height=40, text='返回',
    onClick = function() dlg.close() end,
  }
end

-- 个股详情页
-- 注意：所有局部闭包捕获的变量必须先声明后使用，否则 Lua 词法作用域会把
-- 它们解析为全局 nil，导致函数在绘制阶段抛错、后续控件全部消失。
openStockDetail = function(id)
  if stockDialog and stockDialog.content and stockDialog.content:isValid() then return end
  local _, co = findCompany(id)
  if not co then Debug.toast('股票不存在'); return end
  ensureSecurities()
  local st = getStore()

  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='个股详情', width=772, height=510,
    closeable=true, pause=false, onClose=function() stockDialog=nil end,
  }
  stockDialog = dlg
  local c = dlg.content

  -- 股票名 Title（破产加后缀）
  local title = c:addLabel{ x=14, y=10, width=320, height=30, text=companyDisplayName(co) }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 价格/涨跌副标题
  local chg = num(co.changePct)
  local up = chg >= 0
  c:addLabel{ x=14, y=44, width=524, height=24,
              text=string.format('¤ %.2f　%s%.2f%%　估值 ¤ %s　开盘 ¤ %.2f',
                    num(co.price), up and '▲ +' or '▼ ', chg,
                    TheoTown.formatNumber(num(co.valuation), false, true), num(co.openPrice)) }

  -- K 线缩放档位：必须在缩放按钮闭包之前声明（历史 bug：声明在后导致整页空白）
  local kZoom = 1
  local kZoomLbl = c:addLabel{ x=668, y=44, width=90, height=24,
                               text='×' .. ZOOM_LEVELS[kZoom] }
  c:addButton{ x=540, y=44, width=34, height=24, text='－',
               onClick=function() kZoom=zoomClamp(kZoom-1); kZoomLbl:setText('×'..ZOOM_LEVELS[kZoom]) end }
  c:addButton{ x=578, y=44, width=34, height=24, text='＋',
               onClick=function() kZoom=zoomClamp(kZoom+1); kZoomLbl:setText('×'..ZOOM_LEVELS[kZoom]) end }
  c:addButton{ x=616, y=44, width=46, height=24, text='重置',
               onClick=function() kZoom=1; kZoomLbl:setText('×'..ZOOM_LEVELS[kZoom]) end }

  -- K 线 Canvas
  c:addCanvas{
    x=14, y=74, width=744, height=238,
    onDraw = function(self, rx, ry, rw, rh)
      drawCandlestick(rx, ry, rw, rh, zoomWindow(companyBars(co), kZoom))
    end,
  }

  -- 交易区：数量输入 + 杠杆滑块，金额随输入即时计算（无需再点「设定」）
  local leverage = 1
  c:addLabel{ x=14, y=326, width=200, height=24,
              text='¤ ' .. string.format('%.2f', num(co.price)) .. ' / 股' }
  c:addLabel{ x=14, y=358, width=42, height=24, text='数量' }
  local tfQty = c:addTextField{ x=56, y=354, width=100, height=26, text='100' }
  c:addLabel{ x=210, y=358, width=48, height=24, text='杠杆' }
  c:addSlider{
    x=258, y=354, width=130, height=26,
    minValue=1, maxValue=math.max(1, st.market.maxLeverage),
    getValue = function() return leverage end,
    setValue = function(v) leverage = clamp(math.floor(v + 0.5), 1, st.market.maxLeverage) end,
    getText = function(v) return math.floor(v + 0.5) .. '×' end,
  }

  local function readQty()
    local q = tonumber(tfQty:getText())
    if not q or q <= 0 then return nil end
    return clamp(math.floor(q), 1, 100000)
  end

  -- 读取局内金钱（官方 City.getMoney；缺失时返回 nil 表示不做余额预检）
  local function readMoney()
    if City.getMoney then
      local ok, m = pcall(City.getMoney)
      if ok and type(m) == 'number' and m == m then return m end
    end
    return nil
  end
  local function moneyText(v)
    return TheoTown.formatNumber(math.floor(num(v)), false, true)
  end
  -- 个股买卖属于玩家主动交易，始终在模内模拟资金池结算，不触碰游戏真实金钱。
  -- 买入扣池内资金、卖出回款入池；「经济模拟」开关只影响公司盈亏等被动结算。

  -- 金额画布：每帧读取输入框，立即算出买入所需金额 / 出售回款与收益
  c:addCanvas{
    x=14, y=386, width=374, height=54,
    onDraw = function(self, rx, ry, rw, rh)
      Drawing.setClipping(rx, ry, rw, rh)
      Drawing.setColor(255, 255, 255); Drawing.drawRect(rx, ry, rw, rh)
      local q = tonumber(tfQty:getText()) or 0
      q = clamp(math.floor(q), 0, 100000)
      local port = st.portfolio[co.id] or { shares=0, avgPrice=0 }
      local price = num(co.price)
      local cost = math.floor(price * q * leverage + 0.5)
      local sold = math.min(q, port.shares)
      local proceeds = math.floor(price * sold * leverage + 0.5)
      local profit = (price - num(port.avgPrice)) * sold * leverage
      Drawing.setColor(90, 96, 104)
      Drawing.drawText(string.format('模拟 买入 %d 股需 ¤ %s（%d×，扣模拟资金）',
        q, moneyText(cost), leverage), rx + 6, ry + 2)
      local pc = profit >= 0 and UP_COLOR or DOWN_COLOR
      Drawing.setColor(pc[1], pc[2], pc[3])
      Drawing.drawText(string.format('模拟 出售 %d 股 · 回款 ¤ %s · 收益 ¤ %s',
        sold, moneyText(proceeds), moneyText(profit)), rx + 6, ry + 20)
      Drawing.setColor(47, 111, 176)
      Drawing.drawText('模拟资金池 ¤ ' .. moneyText(st.simCash), rx + 6, ry + 38)
      Drawing.resetClipping(); Drawing.reset()
    end,
  }

  -- 买入：从模拟资金池扣除成本（不触碰游戏真实金钱），余额不足则拦截
  c:addButton{
    x=14, y=446, width=88, height=30, text='买入',
    onClick = function()
      local q = readQty()
      if not q then Debug.toast('请输入买入数量'); return end
      local price = num(co.price)
      local cost = math.floor(price * q * leverage + 0.5)
      if cost > num(st.simCash) then
        Debug.toast(string.format('模拟资金不足：需 ¤ %s，可用 ¤ %s',
          moneyText(cost), moneyText(st.simCash)))
        return
      end
      st.simCash = num(st.simCash) - cost
      local port = st.portfolio[co.id] or { shares=0, avgPrice=0, leverage=1 }
      local newShares = port.shares + q
      port.avgPrice = (port.avgPrice * port.shares + price * q) / math.max(newShares, 1)
      port.shares = newShares
      port.leverage = leverage
      st.portfolio[co.id] = port
      logEvent(st, string.format('模拟买入 %s %d 股 · 扣模拟资金 ¤ %s（余额 ¤ %s）',
        companyDisplayName(co), q, moneyText(cost), moneyText(st.simCash)))
      Debug.toast(string.format('模拟买入 %d 股 · 扣款 ¤ %s · 余额 ¤ %s',
        q, moneyText(cost), moneyText(st.simCash)))
    end,
  }
  -- 抛售：回款计入模内模拟资金池（可用于公司融资），不触碰游戏真实金钱
  c:addButton{
    x=110, y=446, width=88, height=30, text='抛售',
    onClick = function()
      local q = readQty()
      if not q then Debug.toast('请输入出售数量'); return end
      local port = st.portfolio[co.id]
      if not port or port.shares <= 0 then Debug.toast('无持仓'); return end
      local sold = math.min(q, port.shares)
      local price = num(co.price)
      local proceeds = math.floor(price * sold * leverage + 0.5)
      local profit = (price - num(port.avgPrice)) * sold * leverage
      st.simCash = num(st.simCash) + proceeds
      port.shares = math.max(0, port.shares - sold)
      if port.shares == 0 then port.avgPrice = 0 end
      st.portfolio[co.id] = port
      logEvent(st, string.format('模拟卖出 %s %d 股 · 回款 ¤ %s 入资金池 · 收益 ¤ %s',
        companyDisplayName(co), sold, moneyText(proceeds), moneyText(profit)))
      Debug.toast(string.format('模拟卖出 %d 股 · 回款 ¤ %s 入资金池 · 收益 ¤ %s',
        sold, moneyText(proceeds), moneyText(profit)))
    end,
  }
  -- 持仓自绘：买卖后自动刷新，不与静态 Label 脱节
  c:addCanvas{
    x=206, y=448, width=184, height=28,
    onDraw = function(self, rx, ry, rw, rh)
      local port = st.portfolio[co.id] or { shares=0 }
      Drawing.setColor(60, 60, 60)
      Drawing.drawText('持仓 ' .. port.shares .. ' 股', rx + 2, ry + 6)
      Drawing.reset()
    end,
  }

  -- 股民言论：按当前涨跌生成，模式由交易设置决定（评论式 / 弹幕式）
  local msgs = refreshChatter(co)
  local bandTag = { rally='【大涨】', up='【涨】', flat='【平】', down='【跌】', crash='【大跌】' }
  if (st.market.chatterMode or 'comment') == 'barrage' then
    local BARRAGE_W = 342
    local barrages = {}
    for i, m in ipairs(msgs) do
      local text = (type(m) == 'table') and m.text or tostring(m)
      local band = (type(m) == 'table' and m.band) or chatterBand(chg)
      barrages[i] = {
        text = text, band = band,
        x = (i - 1) * 62, y = ((i - 1) % 5) * 24 + 4,
        speed = 0.5 + (i % 3) * 0.25,
      }
    end
    c:addCanvas{
      x=416, y=324, width=342, height=136,
      onUpdate = function(self)
        for _, b in ipairs(barrages) do
          b.x = b.x - b.speed
          if b.x < -#b.text * 12 - 20 then b.x = BARRAGE_W end
        end
      end,
      onDraw = function(self, rx, ry, rw, rh)
        Drawing.setClipping(rx, ry, rw, rh)
        Drawing.setColor(255, 255, 255); Drawing.drawRect(rx, ry, rw, rh)
        local sx = rw / BARRAGE_W
        for _, b in ipairs(barrages) do
          local col = CHATTER_COLORS[b.band] or CHATTER_COLORS.flat
          Drawing.setColor(col[1], col[2], col[3])
          Drawing.drawText(b.text, rx + b.x * sx, ry + b.y * sx)
        end
        Drawing.resetClipping(); Drawing.reset()
      end,
    }
  else
    local chat = c:addListBox{ x=416, y=324, width=342, height=136 }
    for _, m in ipairs(msgs) do
      local text = (type(m) == 'table') and m.text or tostring(m)
      local band = (type(m) == 'table' and m.band) or chatterBand(chg)
      local col = CHATTER_COLORS[band] or CHATTER_COLORS.flat
      local row = chat:addCanvas{ height=26 }
      row:addCanvas{
        x=5, y=7, width=5, height=12,
        onDraw = function(self, bx, by, bw, bh)
          Drawing.setColor(col[1], col[2], col[3]); Drawing.drawRect(bx, by, bw, bh); Drawing.reset()
        end,
      }
      row:addLabel{ x=14, y=3, width=320, height=20,
                    text=(bandTag[band] or '') .. text }
    end
  end

  -- 返回
  c:addButton{
    x=638, y=432, width=120, height=32, text='返回',
    onClick = function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3g. 需求系统：四类货物 + 多段进度条
--     对话框 772 x 510；坐标相对 dialog.content（= HTML 坐标 - 126,44）
--------------------------------------------------------------------------------

local demandDialog = nil
local demandCatIndex = 1

-- 货物类别定义（顺序 = 标签栏顺序）
local GOODS_CATEGORIES = {
  { name='食物', en='Food',     goods={'肉类','鱼类','蛋类','奶类','稻米','面粉','酒类'} },
  { name='服饰', en='Clothes',  goods={'衣装','奢侈品'} },
  { name='娱乐', en='Leisure',  goods={'娱乐服务'} },
  { name='生产', en='Goods',    goods={'电子元器件','软件','金属','石材','木材','棉花'} },
}

-- 分区扫描：统计商业/办公、工业、农业建筑数量，并各留一个 draft 供公司建设复用。
-- 农业区通过 draft id 关键词识别（farm/agri/ranch），其余工业建筑归为工业区。
scanZones = function()
  local info = { com=0, ind=0, agr=0, comDraft=nil, indDraft=nil, agrDraft=nil }
  if not (City.countBuildings and City.getBuilding) then return info end
  local ok, count = pcall(City.countBuildings)
  if not ok or type(count) ~= 'number' then return info end
  for i = 1, count do
    local ok2, x, y = pcall(City.getBuilding, i)
    if ok2 and type(x) == 'number' and type(y) == 'number' then
      local d = Tile and Tile.getBuildingDraft and Tile.getBuildingDraft(x, y)
      if d then
        local okC, isC = pcall(function() return d:isCommercial() end)
        local okI, isI = pcall(function() return d:isIndustrial() end)
        if okC and isC then
          info.com = info.com + 1
          info.comDraft = info.comDraft or d
        elseif okI and isI then
          local id = ''
          local okId, got = pcall(function() return d.id end)
          if okId and type(got) == 'string' then id = got:lower() end
          if id:find('farm') or id:find('agri') or id:find('ranch') then
            info.agr = info.agr + 1
            info.agrDraft = info.agrDraft or d
          else
            info.ind = info.ind + 1
            info.indDraft = info.indDraft or d
          end
        end
      end
    end
  end
  return info
end

-- 分区 → 自产比例加成：工业区提高石材/木材/金属；农业区提高肉/鱼/蛋/奶/稻米；
-- 办公与商业区提高电子元器件/软件。
local function selfRateBonus(gname, zones)
  local b = 0
  if zones.ind > 0 and (gname == '金属' or gname == '石材' or gname == '木材') then
    b = zones.ind * 0.02
  elseif zones.agr > 0 and (gname == '肉类' or gname == '鱼类' or gname == '蛋类'
                            or gname == '奶类' or gname == '稻米') then
    b = zones.agr * 0.03
  elseif zones.com > 0 and (gname == '电子元器件' or gname == '软件') then
    b = zones.com * 0.02
  end
  return clamp(b, 0, 0.6)
end

-- 每月按最新分区结构刷新自产比例（新建区次月生效）
local function refreshDemandSelfRate(st)
  local zones = scanZones()
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    for gi, gname in ipairs(cat.goods) do
      local d = st.demand[ci] and st.demand[ci][tostring(ci) .. '_' .. tostring(gi)]
      if d then
        local target = clamp(num(d.baseRate) + selfRateBonus(gname, zones), 0, 0.95)
        local need = num(d.need)
        d.pro = need * target
        d.imp = math.max(0, need - d.pro)
      end
    end
  end
end

-- 需求数据初始化：基于城市人口规模推导各货物需求/持有/自产/进口
-- 每个货物 {need, hold, pro, imp}；只读官方数据 + 模内模拟
local function ensureDemand()
  local st = getStore()
  local pop =
      num(City.getPeople(0)) + num(City.getPeople(1)) + num(City.getPeople(2))
  local jobs =
      num(City.getCommercialJobs(0)) + num(City.getCommercialJobs(1)) + num(City.getCommercialJobs(2))
    + num(City.getIndustrialJobs(0)) + num(City.getIndustrialJobs(1)) + num(City.getIndustrialJobs(2))
  local scale = clamp(pop / 1000, 0.2, 20)
  local zones = scanZones()

  for ci, cat in ipairs(GOODS_CATEGORIES) do
    st.demand[ci] = st.demand[ci] or {}
    for gi, gname in ipairs(cat.goods) do
      local key = tostring(ci) .. '_' .. tostring(gi)
      if not st.demand[ci][key] then
        local seed = ci * 100 + gi
        local need = (40 + City.noise(seed, 17) * 60) * scale
        local baseRate = clamp(0.2 + jobs / math.max(pop, 1) * 0.3 + City.noise(seed, 31) * 0.4, 0, 0.95)
        local selfRate = clamp(baseRate + selfRateBonus(gname, zones), 0, 0.95)
        local hold = need * (0.3 + City.noise(seed, 23) * 0.6)
        local pro  = need * selfRate
        local imp  = math.max(0, need - pro)
        st.demand[ci][key] = { name=gname, need=need, hold=hold, pro=pro, imp=imp, baseRate=baseRate }
      end
    end
  end
end

-- 需求满足度 / 人口影响（供副标题与第 8 块 tick 使用）
local function demandSummary()
  local st = getStore()
  local totalNeed, totalGap = 0, 0
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    for gi = 1, #cat.goods do
      local d = st.demand[ci][tostring(ci) .. '_' .. tostring(gi)]
      if d then
        totalNeed = totalNeed + num(d.need)
        totalGap = totalGap + math.max(0, num(d.need) - num(d.hold))
      end
    end
  end
  local satisfy = clamp(1 - totalGap / math.max(totalNeed, 1), 0, 1)
  return satisfy, totalGap
end

local function openDemandPage()
  if demandDialog and demandDialog.content and demandDialog.content:isValid() then return end
  ensureDemand()
  local st = getStore()

  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='需求系统', width=772, height=510,
    closeable=true, pause=false, onClose=function() demandDialog=nil end,
  }
  demandDialog = dlg
  local c = dlg.content

  -- 标题：HTML (140,56) -> (14,12)
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text='需求系统' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 副标题：HTML (140,92) -> (14,48)
  local sub = c:addLabel{ x=14, y=48, width=560, height=22 }
  local function refreshSub()
    local s = demandSummary()
    sub:setText(string.format('需求满足度 %.0f%%', s * 100))
  end
  refreshSub()

  -- 前向声明：货物列表重建（供类别切换与开关回调引用）
  local rebuildGoods
  -- 进度条缩放档位（第 -5 条）
  local demandZoom = 1

  -- 类别标签栏：HTML (140,122,744,36) -> (14,78,744,36)
  local catBtns = {}
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    local b = c:addButton{
      x=14 + (ci - 1) * 96, y=78, width=90, height=36, text=cat.name,
      isPressed = function() return demandCatIndex == ci end,
      onClick = function()
        demandCatIndex = ci
        refreshSub()
        rebuildGoods()
      end,
    }
    catBtns[ci] = b
  end

  -- 货物需求 ListBox：HTML (140,166,560,300) -> (14,122,560,300)
  local list = c:addListBox{ x=14, y=122, width=560, height=300 }
  local rowRefs = {}
  rebuildGoods = function()
    for _, r in ipairs(rowRefs) do r:delete() end
    rowRefs = {}
    local ci = demandCatIndex
    local cat = GOODS_CATEGORIES[ci]
    for gi, gname in ipairs(cat.goods) do
      local d = st.demand[ci][tostring(ci) .. '_' .. tostring(gi)]
      if d then
        local row = list:addCanvas{ height=50 }
        rowRefs[#rowRefs + 1] = row
        -- 货物名 + 类别
        row:addLabel{ x=10, y=4, width=110, height=20, text=d.name }
        local en = row:addLabel{ x=10, y=24, width=110, height=14, text=cat.en }
        if Font and Font.SMALL then en:setFont(Font.SMALL) end
        -- 多段进度条 Canvas
        row:addCanvas{
          x=124, y=12, width=330, height=26,
          onDraw = function(self, rx, ry, rw, rh)
            drawDemandBar(rx, ry, rw, rh, d, st.demandShow, demandZoom)
          end,
        }
        -- 数值
        row:addLabel{ x=468, y=14, width=100, height=22,
                      text='持' .. math.floor(num(d.hold)) .. ' 需' .. math.floor(num(d.need)) }
      end
    end
  end

  -- 图例/开关 Panel：HTML (712,166,172,300) -> (586,122,172,300)
  c:addLabel{ x=586, y=126, width=172, height=22, text='分段显示' }
  local segDefs = {
    {key='hold', name='持有', color=SEG_COLORS.hold},
    {key='pro',  name='自产', color=SEG_COLORS.pro},
    {key='imp',  name='进口', color=SEG_COLORS.imp},
    {key='need', name='需求', color=SEG_COLORS.need},
  }
  local swBtns = {}
  for j, sd in ipairs(segDefs) do
    local ly = 156 + (j - 1) * 44
    -- 色块 Canvas
    c:addCanvas{
      x=586, y=ly+6, width=12, height=12,
      onDraw = function(self, rx, ry, rw, rh)
        Drawing.setColor(sd.color[1], sd.color[2], sd.color[3])
        Drawing.drawRect(rx, ry, rw, rh)
        Drawing.reset()
      end,
    }
    c:addLabel{ x=602, y=ly, width=60, height=24, text=sd.name }
    -- 开关按钮（toggle）
    local b = c:addButton{
      x=660, y=ly+2, width=64, height=22,
      text = st.demandShow[sd.key] and '显示' or '隐藏',
      isPressed = function() return st.demandShow[sd.key] end,
      onClick = function(self)
        st.demandShow[sd.key] = not st.demandShow[sd.key]
        self:setText(st.demandShow[sd.key] and '显示' or '隐藏')
        rebuildGoods()
      end,
    }
    swBtns[sd.key] = b
  end
  c:addLabel{ x=586, y=352, width=172, height=60,
              text='需求缺口影响人口增减；\n公司开设追随需求变化，\n并反馈到市场与股价。' }

  rebuildGoods()

  -- 进度条缩放控制（第 -5 条）
  local dZoomLbl = c:addLabel{ x=430, y=446, width=100, height=32,
                               text='条缩放 ×' .. ZOOM_LEVELS[demandZoom] }
  local function applyDZoom(delta)
    demandZoom = zoomClamp(demandZoom + delta)
    dZoomLbl:setText('条缩放 ×' .. ZOOM_LEVELS[demandZoom])
  end
  c:addButton{ x=356, y=444, width=32, height=34, text='－',
               onClick=function() applyDZoom(-1) end }
  c:addButton{ x=392, y=444, width=32, height=34, text='＋',
               onClick=function() applyDZoom(1) end }

  -- 返回：HTML (764,482,120,40) -> (638,438,120,40)
  c:addButton{
    x=638, y=438, width=120, height=40, text='返回',
    onClick = function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3h. 月度决策：公司 / 证券 / 需求（第 8 块，直接写 Lua，无预览页）
--     所有决策只在 getStore() 内部模拟；绝不修改游戏金钱、人口、经济上限。
--------------------------------------------------------------------------------

-- 向序列追加并限制长度（FIFO）
local function pushCapped(arr, v, cap)
  arr[#arr + 1] = v
  while #arr > cap do table.remove(arr, 1) end
end

-- 行业 → 需求类别映射（用于把货物供需景气传导到公司经营与股价）
local INDUSTRY_DEMAND_MAP = {
  ['科技']='生产', ['制造']='生产', ['建筑']='生产', ['金融']='生产', ['能源']='生产',
  ['农业']='食物', ['物流']='食物', ['商业']='服饰', ['服务']='娱乐', ['文化']='娱乐',
}

-- 某类别的供需缺口率 0..1
local function categoryGapRate(st, catIndex)
  local cat = GOODS_CATEGORIES[catIndex]
  if not cat then return 0 end
  local need, gap = 0, 0
  for gi = 1, #cat.goods do
    local d = st.demand[catIndex][tostring(catIndex) .. '_' .. tostring(gi)]
    if d then
      need = need + num(d.need)
      gap = gap + math.max(0, num(d.need) - num(d.hold))
    end
  end
  return clamp(gap / math.max(need, 1), 0, 1)
end

-- 行业景气度 = 1 - 相关类别缺口率（越高越景气）
local function industryProsperity(st, industry)
  local want = INDUSTRY_DEMAND_MAP[industry]
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    if cat.name == want then return 1 - categoryGapRate(st, ci) end
  end
  local s = demandSummary()
  return s
end

-- 景气度中性基准：自产/需求（景气度）长期均值约 0.6，
-- 收入/利润漂移以此为零点，景气高于它则扩张、低于它则收缩。
local PROSPERITY_NEUTRAL = 0.6

-- 更新单家公司月度经营（只读需求数据 + 模内噪声）
local function updateCompanyFinance(st, co, month)
  local f = co.finance
  local prosperity = industryProsperity(st, co.industry)
  local n = City.noise((co.seed or 1) + month * 0.37, 57)
  local revTrend = (prosperity - PROSPERITY_NEUTRAL) * 0.12 + (n - 0.5) * 0.06
  f.revenue = math.max(1000, math.floor(f.revenue * (1 + revTrend)))
  local profit = clamp(num(f.profit) + (prosperity - PROSPERITY_NEUTRAL) * 6
                       + (City.noise(month, co.seed or 1) - 0.5) * 5, -30, 40)
  f.profit = math.floor(profit * 10) / 10
  f.cost   = math.floor(f.revenue * (1 - f.profit / 100))
  f.equity = f.equity + f.revenue * f.profit / 100          -- 净利润累积
  f.debt   = math.floor(f.debt * 1.01)                     -- 债务月息 1%
  co.history = co.history or {}
  co.history.profit = co.history.profit or {}
  pushCapped(co.history.profit, f.profit, 24)
end

-- 单公司决策：破产 / 上市 / 贷款 / 融资（返回决策名或 nil）
local function companyDecision(st, co)
  if co.status ~= 'active' then return nil end
  local f = co.finance
  local rev = f.revenue

  -- 破产：资不抵债
  if f.equity < 0 or (f.debt > f.equity * 3 and f.profit < 0) then
    co.status = 'bankrupt'
    logEvent(st, string.format('%s 资不抵债，宣告破产', co.name))
    return '破产'
  end

  -- 上市：未上市且规模达标
  if not co.listed and f.equity > rev * 2.5 and rev > 150000 then
    co.listed = true
    co.price = math.floor((30 + City.noise(co.seed or 1, 61) * 120) * 100) / 100
    co.shares = co.shares or 1000
    co.closes = {}
    for k = 1, 40 do co.closes[k] = co.price end
    co.openPrice = co.price
    co.valuation = math.floor(co.price * co.shares * 1.1)
    co.changePct = 0
    logEvent(st, string.format('%s 达到上市标准，正式挂牌', co.name))
    return '上市'
  end

  -- 贷款：亏损且负债率尚可时补充流动资金
  if f.profit < 0 and f.debt < f.equity * 2 then
    local loan = math.floor(rev * 0.3)
    f.debt = f.debt + loan
    f.equity = f.equity + loan * 0.8
    logEvent(st, string.format('%s 获流动资金贷款 %s', co.name, TheoTown.formatNumber(loan)))
    return '贷款'
  end

  -- 股权融资：盈利但权益偏低时增发（公众持股上升）
  if f.profit > 8 and f.equity < rev * 1.2 then
    local raise = math.floor(rev * 0.5)
    f.equity = f.equity + raise
    for _, sh in ipairs(co.shareholders) do
      if sh.name == '公众' then sh.pct = clamp(sh.pct + 5, 0, 80) end
      if sh.name == '创始人' then sh.pct = clamp(sh.pct - 5, 10, 100) end
    end
    logEvent(st, string.format('%s 完成股权融资 %s', co.name, TheoTown.formatNumber(raise)))
    return '融资'
  end
  return nil
end

-- 收购：强势公司收购体量小且亏损的活跃公司
local function acquisitionPass(st)
  for _, acq in ipairs(st.companies) do
    if acq.status == 'active' and acq.finance.equity > 500000 and acq.finance.profit > 10 then
      for _, target in ipairs(st.companies) do
        if target.status == 'active' and target.id ~= acq.id
           and target.finance.equity < acq.finance.equity * 0.15
           and target.finance.profit < 0 then
          target.status = 'acquired'
          target.acquirer = acq.id
          acq.finance.equity = acq.finance.equity + target.finance.equity * 0.5
          acq.relations[target.id] = 'acquired'
          logEvent(st, string.format('%s 收购了 %s', acq.name, target.name))
          break
        end
      end
    end
  end
end

-- 证券市场月度更新：价格随盈利与景气波动，应用涨跌停，滚动收盘价
local function updateSecurities(st, month)
  local up   = num(st.market.limitUp);   if up <= 0 then up = 10 end
  local down = num(st.market.limitDown); if down <= 0 then down = 10 end
  for _, co in ipairs(st.companies) do
    if co.listed and co.status == 'active' then
      local prosperity = industryProsperity(st, co.industry)
      local n = City.noise((co.seed or 1) + month * 0.53, 71)
      local pct = num(co.finance.profit) * 0.35 + (prosperity - PROSPERITY_NEUTRAL) * 20 + (n - 0.5) * 6
      pct = clamp(pct, -down, up)                             -- 涨跌停限制
      local prev = co.price
      local newPrice = math.floor(math.max(1, prev * (1 + pct / 100)) * 100) / 100
      co.openPrice = prev
      co.price = newPrice
      co.changePct = pct
      co.valuation = math.floor(newPrice * num(co.shares) * 1.1)
      co.closes = co.closes or {}
      pushCapped(co.closes, newPrice, 40)
      local pos = st.portfolio[co.id]
      if pos then pos.lastPrice = newPrice end                -- 仅更新模内持仓市值
      local ch = st.chatter[co.id] or {}
      local msg = (pct > 2) and '放量上涨，追一波！'
               or (pct < -2) and '跌破支撑，赶紧跑'
               or '横盘震荡，继续观望'
      table.insert(ch, msg)
      while #ch > 12 do table.remove(ch, 1) end
      st.chatter[co.id] = ch
    elseif co.status ~= 'active' and co.listed then
      co.changePct = -down
    end
  end
  -- 杠杆约束：不超过设置的最大杠杆倍率
  local maxLev = num(st.market.maxLeverage)
  if maxLev > 0 then
    for _, pos in pairs(st.portfolio) do
      if num(pos.leverage) > maxLev then pos.leverage = maxLev end
    end
  end
end

-- 需求月度演化：缺口驱动模内人口趋势；旺盛行业催生新公司
local function demandTick(st, month)
  refreshDemandSelfRate(st)   -- 分区变化 → 货物自产比例更新
  local satisfy = demandSummary()
  st.demand = st.demand or {}
  local prev = num(st.demand.popTrend)
  if prev <= 0 then prev = 100 end
  st.demand.popTrend = math.floor((prev + (satisfy - 0.85) * 6) * 10) / 10
  st.demand.lastSatisfy = math.floor(satisfy * 1000) / 10

  -- 缺口最大的类别最可能开设新公司
  local worstCi, worstGap = 0, 0
  for ci = 1, #GOODS_CATEGORIES do
    local g = categoryGapRate(st, ci)
    if g > worstGap then worstGap = g; worstCi = ci end
  end
  local openSeed = City.noise(month * 0.91, 97)
  -- 公司诞生三条件（人口>0 / 市场需求>0 / 就业需求>0）缺一不可；
  -- 且必须有一栋空闲建筑可绑定（一家公司绑定一栋建筑）。
  if worstCi > 0 and worstGap > 0.25 and satisfy > 0.4 and openSeed > 0.66
     and #st.companies < 24 and canCreateCompany(st) then
    local b = pickFreeBuilding(st)
    if b then
      local co = makeCompany(st, st.companySeq + 1 + month, b)
      st.companies[#st.companies + 1] = co
      ensureSecurities()   -- 让新公司补齐证券字段（如被判定上市）
      logEvent(st, string.format('%s 行业需求旺盛，%s 新设成立于 (%d,%d)',
        GOODS_CATEGORIES[worstCi].name, co.name, b.x, b.y))
    end
  end
end

-- 月度结算：居民收入 + 玩家持股分红 + 需求进口依赖盈亏，净额转入模拟资金池。
-- 真实模式暂未开放，所有结算均在模内进行，不触碰游戏真实金钱。
-- 返回本次转入模拟资金池的净额（正=收入，负=支出）
local function realEconomyTick(st)

  -- 1) 玩家持股分红：二级市场持仓 + 股东结构中玩家参与比例（创始人视为玩家）
  local dividend = 0
  for _, co in ipairs(st.companies) do
    if co.listed and co.status == 'active' then
      local f = co.finance or {}
      local port = st.portfolio[co.id]
      local sharePct = num(port and port.shares) / math.max(num(co.shares), 1)
      local founderPct = 0
      for _, sh in ipairs(co.shareholders or {}) do
        if sh.name == '创始人' then founderPct = num(sh.pct) / 100 end
      end
      local playerPct = (co.owner == 0) and founderPct or 0
      local profit = num(f.profit) / 100 * num(f.revenue)
      dividend = dividend + profit * clamp(sharePct + playerPct, 0, 1) * 0.02
    end
  end

  -- 2) 需求进口依赖：自产比例高则盈，进口比例高则亏
  local demandNet = 0
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    for gi = 1, #cat.goods do
      local d = st.demand[ci] and st.demand[ci][tostring(ci) .. '_' .. tostring(gi)]
      if d then
        local need = num(d.need)
        local net = (num(d.pro) - num(d.imp)) / math.max(need, 1)
        demandNet = demandNet + need * net * 0.5
      end
    end
  end

  -- 3) 居民收入：模拟模式下作为模组每月收入的一部分
  local wageModel = st.wageModel or estimateResidentIncome(st)
  local residentIncome = math.floor(num(wageModel.monthlyTotal))

  local credit = dividend + demandNet + residentIncome
  local delta = math.floor(credit)
  local applied = false
  if delta ~= 0 then
    -- 模拟模式：模组收入统一转入模拟资金池，不触碰游戏真实金钱
    -- 资金池下限为 0，避免模组亏损把池子扣成负数
    st.simCash = math.max(0, num(st.simCash) + delta)
    applied = true
  end

  -- 模组收支明细：正项计收入、负项计支出，净额已转入模拟资金池，供经济日志页展示
  st.financeReport = {
    month    = st.month or 0,
    resident = residentIncome,
    dividend = math.floor(dividend),
    demand   = math.floor(demandNet),
    income   = math.floor(math.max(0, dividend) + math.max(0, demandNet)) + residentIncome,
    expense  = math.floor(math.max(0, -dividend) + math.max(0, -demandNet)),
    net      = delta,
    applied  = applied,
  }

  if delta ~= 0 then
    logEvent(st, string.format('模拟结算：%s %s（居民收入 %s，持股分红 %s，需求盈亏 %s；%s）',
      delta > 0 and '模组收入转入模拟资金池' or '模组净支出', TheoTown.formatNumber(math.abs(delta)),
      TheoTown.formatNumber(residentIncome), TheoTown.formatNumber(math.floor(dividend)),
      TheoTown.formatNumber(math.floor(demandNet)), applied and '已转入资金池' or '无变动'))
  end
  return delta
end

-- 月度总调度
local function monthlyTick()
  local st = getStore()
  st.month = (st.month or 0) + 1
  local satisfy = demandSummary()
  syncCompaniesWithZones()   -- 建议-1：商业/办公区扩张 → 新设公司
  listingTick(st)            -- 公司上市：随机模式 20 年批次
  constructionTick(st)       -- 公司建设：允许时沿路建子公司
  for _, co in ipairs(st.companies) do
    updateCompanyFinance(st, co, st.month)
    companyDecision(st, co)
  end
  acquisitionPass(st)
  updateSecurities(st, st.month)
  demandTick(st, st.month)
  realEconomyTick(st)        -- 模拟模式：把模组收支净额转入模拟资金池
  logEvent(st, string.format('第 %d 月结算完成 · 需求满足度 %.0f%%', st.month, satisfy * 100))
end

-- 经济日志对话框：展示每月 tick 决策结果
local logDialog = nil
local function openEconomicLog()
  if logDialog and logDialog.content and logDialog.content:isValid() then return end
  local dlg = createDraggableWindow{
    icon = Icon.SETTINGS, title = '经济日志',
    width = 772, height = 510, closeable = true,
  }
  logDialog = dlg
  dlg.onClose = function() logDialog = nil end
  local c = dlg.content
  c:addLabel{ x=14, y=12, width=400, height=32, text='经济日志' }
  local st = getStore()
  c:addLabel{
    x=14, y=48, width=740, height=22,
    text=string.format('已运行 %d 个月 · 模内人口趋势 %.1f · 仅模内模拟，不影响游戏经济',
      st.month or 0, num(st.demand.popTrend)),
  }
  local list = c:addListBox{ x=14, y=78, width=744, height=388 }
  st.events = st.events or {}
  if #st.events == 0 then
    local row = list:addCanvas{ height=30 }
    row:addLabel{ x=8, y=6, width=660, height=20, text='尚无结算记录，度过一个月后自动生成' }
  end
  for _, ev in ipairs(st.events) do
    local row = list:addCanvas{ height=30 }
    row:addLabel{ x=8, y=6, width=64, height=20, text='第' .. tostring(ev.m) .. '月' }
    row:addLabel{ x=78, y=6, width=650, height=20, text=ev.text }
  end
  c:addButton{ x=638, y=474, width=120, height=32, text='返回',
    onClick=function() dlg.close() end }
end

--------------------------------------------------------------------------------
-- 3g. 界面设置：统一缩放滚动条 + 空白页面预览
--     说明：官方脚本 API 无法把选项注入游戏原生「设置」界面（无对应回调），
--     故本页作为模组的设置入口，从「经济」菜单进入。偏好存当前存档，
--     每个存档的窗口大小彼此独立。
--------------------------------------------------------------------------------

local uiSettingsDialog = nil
local previewDialog = nil

-- 前向声明：预览页「返回设置」按钮引用（避免闭包捕获 nil）
local openUiSettings

-- 打开一个按当前缩放渲染的空白示例窗口（直观确认尺寸）
local function openPreviewPage()
  if previewDialog and previewDialog.content and previewDialog.content:isValid() then
    return
  end
  local dlg = createDraggableWindow{
    title='页面尺寸预览', width=620, height=360,
    pause=false, onClose=function() previewDialog=nil end,
  }
  previewDialog = dlg
  local c = dlg.content
  local t = c:addLabel{ x=14, y=12, width=400, height=30, text='空白页面预览' }
  if Font and Font.BIG then t:setFont(Font.BIG) end
  -- 示例内容：一块自绘画布 + 两行示例文本，体现信息密度
  c:addCanvas{
    x=14, y=76, width=560, height=180,
    onDraw = function(self, rx, ry, rw, rh)
      Drawing.setClipping(rx, ry, rw, rh)
      Drawing.setColor(247, 249, 251) Drawing.drawRect(rx, ry, rw, rh)
      Drawing.setColor(210, 216, 224) Drawing.drawRect(rx, ry, rw, 1)
      for i=1,3 do
        local ly = ry + 24 + (i-1)*52
        Drawing.setColor(226, 232, 238) Drawing.drawRect(rx+16, ly, rw-32, 40)
        Drawing.setColor(150, 160, 172)
        Drawing.drawText('示例内容 '..i, rx+28, ly+12)
      end
      Drawing.resetClipping(); Drawing.reset()
    end,
  }
  c:addButton{ x=14, y=268, width=120, height=34, text='返回设置',
    onClick=function() dlg.close(); openUiSettings() end }
  c:addButton{ x=638, y=268, width=120, height=34, text='关闭',
    onClick=function() dlg.close() end }
end

openUiSettings = function()
  if uiSettingsDialog and uiSettingsDialog.content and uiSettingsDialog.content:isValid() then
    return
  end
  local st = getStore()
  local dlg = createDraggableWindow{
    title='界面设置', width=620, height=360,
    pause=false, onClose=function() uiSettingsDialog=nil end,
  }
  uiSettingsDialog = dlg
  local c = dlg.content

  local t = c:addLabel{ x=14, y=12, width=400, height=30, text='界面设置' }
  if Font and Font.BIG then t:setFont(Font.BIG) end

  -- 当前缩放数值（实时刷新）
  local scaleLbl = c:addLabel{ x=14, y=84, width=200, height=28 }
  local function refreshLbl()
    scaleLbl:setText(string.format('页面缩放：%.0f%%', getUiScale() * 100))
  end
  refreshLbl()

  -- 滚动条：getValue/setValue 回调（官方 Slider 不自存数值）
  c:addSlider{
    x=14, y=118, width=560, height=30,
    minValue=UI_SCALE_MIN, maxValue=UI_SCALE_MAX,
    getValue=function() return getUiScale() end,
    setValue=function(v) setUiScale(v); refreshLbl() end,
    getText=function(v) return string.format('%.0f%%', v * 100) end,
  }


  -- 预览空白页面按钮
  c:addButton{ x=14, y=210, width=180, height=40, text='◫ 预览空白页面',
    onClick=function()
      dlg.close()
      openPreviewPage()
    end,
  }

  -- 恢复默认
  c:addButton{ x=206, y=210, width=140, height=40, text='↺ 恢复默认',
    onClick=function() setUiScale(1.0); refreshLbl() end,
  }

  -- 保存并返回
  c:addButton{ x=638, y=210, width=120, height=40, text='保存',
    onClick=function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3z. 数据保存与导出
--   保存：所有业务数据都在 City.getStorage()[STORE_KEY]，随存档自动保存。
--   导出：Lua 无直接文件/剪贴板 API，采用双轨：
--     (a) TheoTown.registerCommand('econ_export') 在控制台输出完整 JSON（可复制）；
--     (b) 同步写入 TheoTown.getFileStorage() 全局导出槽（跨存档持久，作兜底）。
--------------------------------------------------------------------------------

local EXPORT_SLOT = 'ttEconLastExport'   -- 全局文件存储里的导出槽键

-- JSON 编解码已提前到文件顶部 0b 节（股民言论独立 JSON 槽与此处导出共用）

-- 生成完整导出 JSON（含存档名、城市信息、全部模组数据）
local function buildExportJson()
  local st = getStore()
  local city = {
    name     = City.getName and City.getName() or '',
    fileName = City.getFileName and City.getFileName() or '',
    year     = City.getYear and City.getYear() or 0,
    month    = City.getMonth and City.getMonth() or 0,
  }
  local payload = {
    format   = 'ttEconExport',
    version  = 1,
    exported = os.date and os.date('%Y-%m-%d %H:%M:%S') or '',
    city     = city,
    data     = st,
  }
  return jsonEncode(payload)
end

-- 执行导出：写入全局槽并返回 JSON 字符串
local function doExport()
  local json = buildExportJson()
  if TheoTown.getFileStorage then
    local ok, fs = pcall(TheoTown.getFileStorage)
    if ok and type(fs) == 'table' then
      fs[EXPORT_SLOT] = json
      fs[EXPORT_SLOT .. 'At'] = os.date and os.date('%Y-%m-%d %H:%M:%S') or ''
    end
  end
  return json
end

local exportDialog = nil
local function openExportPage()
  if exportDialog and exportDialog.content and exportDialog.content:isValid() then return end
  local st = getStore()
  local dlg = createDraggableWindow{
    title='数据保存与导出', width=640, height=430,
    pause=false, onClose=function() exportDialog=nil end,
  }
  exportDialog = dlg
  local c = dlg.content

  local t = c:addLabel{ x=14, y=10, width=500, height=30, text='数据保存与导出' }
  if Font and Font.BIG then t:setFont(Font.BIG) end
  local cityName = City.getName and City.getName() or '当前城市'
  c:addLabel{ x=14, y=44, width=600, height=22,
              text='存档：' .. cityName }

  local statusLbl = c:addLabel{ x=14, y=130, width=600, height=40, text='' }

  -- 导出并刷新状态
  c:addButton{ x=14, y=180, width=200, height=40, text='⤓ 导出到全局槽',
    onClick=function()
      local json = doExport()
      statusLbl:setText('已导出 ' .. #json .. ' 字符')
    end,
  }
  c:addButton{ x=226, y=180, width=200, height=40, text='▣ 查看导出摘要',
    onClick=function()
      local n = #(st.companies or {})
      local h = #(st.history and st.history.GDP or {})
      statusLbl:setText(string.format('公司 %d 家 · 历史 %d 月 · 货物种类 %d',
        n, h, (st.demand and #st.demand) or 0))
    end,
  }
  c:addButton{ x=438, y=180, width=200, height=40, text='⤓ 导出股民言论 JSON',
    onClick=function()
      local json = saveChatterStore(loadChatterStore())
      statusLbl:setText('言论 JSON ' .. #json .. ' 字符')
    end,
  }

  c:addButton{ x=506, y=360, width=120, height=40, text='返回',
    onClick=function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3y. 设定设置中心：顶部导航栏切换「经济日志 / 保存与导出 / 界面设置 / 经济设定」
--     统一窗口 772x510；标签栏占 52 高，内容区 458 高。
--------------------------------------------------------------------------------

local settingsHubDialog = nil
local SETTINGS_TABS = { '经济日志', '保存与导出', '界面设置', '经济设定' }

-- 标签页内容构建器：c 为已按 uiScale 代理的内容面板
local function buildLogContent(c, dlg)
  local st = getStore()
  local t = c:addLabel{ x=14, y=8, width=400, height=30, text=tr('经济日志') }
  if Font and Font.BIG then t:setFont(Font.BIG) end
  c:addLabel{ x=14, y=38, width=740, height=22,
    text=string.format('已运行 %d 个月 · 模内人口趋势 %.1f · 模式=模拟',
      st.month or 0, num(st.demand.popTrend)) }

  -- 模组月度收支：净额已转入模拟资金池
  local fr = st.financeReport or {}
  c:addLabel{ x=14, y=66, width=740, height=20,
    text=string.format('模组月度收支（第%d月）：收入 ¤ %s（居民收入 ¤ %s） · 支出 ¤ %s · 净额 ¤ %s · %s',
      num(fr.month),
      TheoTown.formatNumber(num(fr.income), false, true),
      TheoTown.formatNumber(num(fr.resident), false, true),
      TheoTown.formatNumber(num(fr.expense), false, true),
      TheoTown.formatNumber(num(fr.net), false, true),
      (num(fr.net) == 0) and '无结算' or (fr.applied and '已转入模拟资金池' or '无变动')) }

  -- 模拟资金池：买入扣款、卖出回款、月度净额均在此结算，可在公司详情页用于融资
  c:addLabel{ x=14, y=104, width=740, height=16,
    text=string.format('模拟资金池 ¤ %s',
      TheoTown.formatNumber(num(st.simCash), false, true)) }

  local list = c:addListBox{ x=14, y=122, width=744, height=272 }
  st.events = st.events or {}
  if #st.events == 0 then
    local row = list:addCanvas{ height=30 }
    row:addLabel{ x=8, y=6, width=660, height=20, text='尚无结算记录，度过一个月后自动生成' }
  end
  for _, ev in ipairs(st.events) do
    local row = list:addCanvas{ height=30 }
    row:addLabel{ x=8, y=6, width=64, height=20, text='第' .. tostring(ev.m) .. '月' }
    row:addLabel{ x=78, y=6, width=650, height=20, text=ev.text }
  end
end

local function buildExportContent(c, dlg)
  local st = getStore()
  local t = c:addLabel{ x=14, y=8, width=500, height=30, text=tr('保存与导出') }
  if Font and Font.BIG then t:setFont(Font.BIG) end
  local cityName = City.getName and City.getName() or '当前城市'
  c:addLabel{ x=14, y=40, width=600, height=22,
              text='存档：' .. cityName }
  local statusLbl = c:addLabel{ x=14, y=112, width=600, height=36, text='' }
  c:addButton{ x=14, y=152, width=220, height=38, text='⤓ 导出到全局槽',
    onClick=function()
      local json = doExport()
      statusLbl:setText('已导出 ' .. #json .. ' 字符')
    end }
  c:addButton{ x=244, y=152, width=220, height=38, text='▣ 查看导出摘要',
    onClick=function()
      statusLbl:setText(string.format('公司 %d 家 · 历史 %d 月 · 货物种类 %d',
        #(st.companies or {}), #(st.history and st.history.GDP or {}), (st.demand and #st.demand) or 0))
    end }
  c:addButton{ x=474, y=152, width=220, height=38, text='⤓ 导出股民言论 JSON',
    onClick=function()
      local json = saveChatterStore(loadChatterStore())
      statusLbl:setText('言论 JSON ' .. #json .. ' 字符')
    end }
  c:addLabel{ x=14, y=330, width=600, height=24,
    text='待入账余额：' .. TheoTown.formatNumber(num(st.pendingCredit)) }
end

-- 设置行辅助：标签 + 一组互斥按钮
-- beforeSet 可选：返回 false 则拦截本次切换（用于锁定真实模式）
local function addSettingRow(c, y, label, options, get, set, beforeSet)
  c:addLabel{ x=14, y=y+8, width=150, height=24, text=tr(label) }
  for i, opt in ipairs(options) do
    c:addButton{ x=170 + (i-1)*150, y=y, width=136, height=34,
      text=tr(opt.text),
      isPressed=function() return get() == opt.value end,
      onClick=function()
        if beforeSet and beforeSet(opt.value) == false then return end
        set(opt.value)
        logEvent(getStore(), string.format('%s → %s', label, opt.text))
      end }
  end
end

local function buildUiContent(c, dlg)
  local t = c:addLabel{ x=14, y=8, width=400, height=30, text=tr('界面设置') }
  if Font and Font.BIG then t:setFont(Font.BIG) end
  local scaleLbl = c:addLabel{ x=14, y=76, width=200, height=28 }
  local function refreshLbl() scaleLbl:setText(string.format('页面缩放：%.0f%%', getUiScale()*100)) end
  refreshLbl()
  c:addSlider{ x=14, y=108, width=600, height=30,
    minValue=UI_SCALE_MIN, maxValue=UI_SCALE_MAX,
    getValue=function() return getUiScale() end,
    setValue=function(v) setUiScale(v); refreshLbl() end,
    getText=function(v) return string.format('%.0f%%', v*100) end }
  c:addButton{ x=14, y=196, width=180, height=38, text='◫ 预览空白页面',
    onClick=function() dlg.close(); openPreviewPage() end }
  c:addButton{ x=204, y=196, width=150, height=38, text='↺ 恢复默认',
    onClick=function() setUiScale(1.0); refreshLbl() end }
end

local function buildEconRulesContent(c, dlg)
  local st = getStore()
  local t = c:addLabel{ x=14, y=8, width=400, height=30, text=tr('经济设定') }
  if Font and Font.BIG then t:setFont(Font.BIG) end

  local statusLbl
  local function refreshHints()
    local hTxt = (st.settings.workHours == 'custom')
      and (string.format('%.1f', num(st.settings.customHours)) .. 'h')
      or (tostring(st.settings.workHours) .. 'h')
    statusLbl:setText(string.format(
      '当前状态：上市=%s · 模拟=%s · 建设=%s · 工时=%s · 每周=%s天 · 待入账余额=%s',
      tostring(st.settings.listing), tostring(st.settings.simMode),
      tostring(st.settings.construction), hTxt, tostring(currentWorkDays(st)),
      TheoTown.formatNumber(num(st.pendingCredit))))
  end

  addSettingRow(c, 62, '公司上市', {
      {text='必然', value='always'}, {text='随机', value='random'}, {text='经营', value='operating'} },
    function() return st.settings.listing end,
    function(v) st.settings.listing = v; ensureSecurities(); refreshHints() end)

  addSettingRow(c, 116, '经济模拟', {
      {text='模拟', value='sim'}, {text='真实', value='real'} },
    function() return st.settings.simMode end,
    function(v) st.settings.simMode = v; refreshHints() end,
    function(v)
      if v == 'real' then
        Debug.toast('真实模式暂未开放，当前仅支持模拟模式')
        st.settings.simMode = 'sim'
        refreshHints()
        return false
      end
      return true
    end)

  addSettingRow(c, 170, '公司建设', {
      {text='允许', value='allow'}, {text='否认', value='deny'} },
    function() return st.settings.construction end,
    function(v) st.settings.construction = v; refreshHints() end)

  addSettingRow(c, 224, '语言', {
      {text='中文', value='cn'}, {text='EN', value='en'}, {text='本土(内联翻译)', value='native'} },
    function() return st.settings.language end,
    function(v) st.settings.language = v; refreshHints() end)

  addSettingRow(c, 278, '工作时长', {
      {text='6小时', value='6'}, {text='8小时', value='8'},
      {text='12小时', value='12'}, {text='自定义', value='custom'} },
    function() return st.settings.workHours end,
    function(v) st.settings.workHours = v; refreshHints() end)
  c:addLabel{ x=14, y=314, width=150, height=20, text='自定义时长(<24h)：' }
  local tfCustom = c:addTextField{ x=164, y=310, width=70, height=24,
                                   text=string.format('%.1f', num(st.settings.customHours)) }
  c:addButton{ x=244, y=308, width=60, height=26, text='应用',
    onClick=function()
      local v = tonumber(tfCustom:getText())
      if not v or v < 0.1 or v >= 24 then
        Debug.toast('自定义时长需在 0.1 ~ 23.9 小时之间')
        return
      end
      st.settings.customHours = math.floor(v * 10 + 0.5) / 10
      st.settings.workHours = 'custom'
      Debug.toast('工作时长已设为 ' .. string.format('%.1f', st.settings.customHours) .. ' 小时')
      refreshHints()
    end }

  addSettingRow(c, 344, '每周天数', {
      {text='3天', value=3}, {text='5天', value=5}, {text='7天', value=7} },
    function() return st.settings.workDays end,
    function(v) st.settings.workDays = v; refreshHints() end)

  -- 股票买卖说明：纯模拟，不触碰游戏金钱
  c:addLabel{ x=14, y=418, width=740, height=20,
              text=string.format('当前模拟资金 ¤ %s', TheoTown.formatNumber(num(st.simCash), false, true)) }

  statusLbl = c:addLabel{ x=14, y=430, width=740, height=34, text='' }
  refreshHints()
end

local SETTINGS_BUILDERS = { buildLogContent, buildExportContent, buildUiContent, buildEconRulesContent }

local function openSettingsHub()
  if settingsHubDialog and settingsHubDialog.content and settingsHubDialog.content:isValid() then return end
  local dlg = createDraggableWindow{
    title='设定设置', width=772, height=510, pause=false,
    onClose=function() settingsHubDialog = nil end,
  }
  settingsHubDialog = dlg
  local c = dlg.content
  local tabBtns = {}
  local currentPanel = nil
  local function switchTab(idx)
    if currentPanel and currentPanel:isValid() then currentPanel:delete() end
    currentPanel = c:addPanel{ x=0, y=52, width=772, height=458 }
    SETTINGS_BUILDERS[idx](currentPanel, dlg)
    for k, b in ipairs(tabBtns) do
      b:setText((k == idx and '◆ ' or '') .. tr(SETTINGS_TABS[k]))
    end
  end
  for i, name in ipairs(SETTINGS_TABS) do
    tabBtns[i] = c:addButton{ x=14 + (i-1)*190, y=8, width=180, height=36,
      text=tr(name), onClick=function() switchTab(i) end }
  end
  switchTab(4)   -- 默认落在经济设定
end

--------------------------------------------------------------------------------
-- 4. 入口与生命周期事件
--------------------------------------------------------------------------------

-- 前向声明：入口按钮函数（供 enterCity 的 postpone 兜底调用）
local addEconomyButton

function script:enterCity()
  -- init 阶段城市数据可能尚未就绪，故延迟到进入城市时初始化
  seedHistory()
  computeIndicators()
  -- 顺序：需求先初始化，公司诞生三条件需要读取市场需求；之后证券、UI
  ensureDemand()      -- 需求数据独立于 UI 存在，供模块 8 的月度 tick 决策使用
  ensureCompanies()   -- 公司数据独立于 UI 存在，供模块 8 的月度 tick 决策使用
  ensureSecurities()  -- 证券市场数据独立于 UI 存在
  -- buildCityGUI 因缓存可能不触发，下一帧兜底注入入口按钮
  TheoTown.postpone(addEconomyButton, 150)
end

function script:nextMonth()
  pushHistory()   -- 滚动历史序列（内部已重算指标）
  monthlyTick()   -- 公司/证券/需求的月度决策
end

-- 城市 GUI 入口按钮（胶水代码，不属于已确认的页面布局）
-- 注意：官方文档说明 buildCityGUI 因 GUI 缓存不一定每次进城都触发，
--       因此 enterCity 里也会用 postpone 兜底再调用一次本函数。
addEconomyButton = function()
  if GUI.get('tt_econ_entry') then return true end
  local root = GUI.getRoot()
  if not root then return false end
  -- 位置：左侧原生工具栏第 6 格（用户红框指定）。每格间距 28 GUI 单位：
  --   y=0/28/56/84/112 是原生 5 个图标，第 6 格 y=140 即红框处。
  --   x 为正数表示距左边缘，避免负数把按钮推到屏幕外。
  -- 内置图标：优先经济相关常量，不存在则回退到已验证的 Icon.CITY（避免用不存在的常量报错）
  local econIcon = Icon.MONEY or Icon.ECONOMY or Icon.CITY
  root:addButton{
    id = 'tt_econ_entry',
    x = 4, y = 140, width = 28, height = 28,
    icon = econIcon,
    onClick = function(self)
      GUI.createMenu{
        source = self,
        actions = {
          { text='统计指标', onClick=function() openStatsList() end },
          { text='公司列表', onClick=function() openCompanyList() end },
          { text='证券市场', onClick=function() openMarketList() end },
          { text='需求系统', onClick=function() openDemandPage() end },
          { text='⚙ 设定设置', onClick=function() openSettingsHub() end },
          { text='? 查看说明', onClick=function()
              if _G.TT_ECON_HELP and _G.TT_ECON_HELP.open then
                _G.TT_ECON_HELP.open()
              else
                Debug.toast('查看说明模块未加载，请确认 help.lua 随模组一起安装')
              end
            end },
        },
      }
    end,
  }
  return true
end

function script:buildCityGUI()
  addEconomyButton()
end

-- 启动诊断：确认脚本确实被游戏加载（重启后应弹出一次）
function script:init()
  Debug.toast('经济模组已加载')
end

-- 控制台入口：econ（统计指标）
TheoTown.registerCommand('econ', function()
  openStatsList()
  return '已打开统计指标列表'
end)

TheoTown.registerCommand('company', function()
  openCompanyList()
  return '已打开公司列表'
end)

TheoTown.registerCommand('network', function()
  openNetworkPage(centerCompanyId())
  return '已打开公司关系网络'
end)

TheoTown.registerCommand('market', function()
  openMarketList()
  return '已打开证券市场'
end)

TheoTown.registerCommand('demand', function()
  openDemandPage()
  return '已打开需求系统'
end)

TheoTown.registerCommand('log', function()
  openEconomicLog()
  return '已打开经济日志'
end)

TheoTown.registerCommand('ui', function()
  openUiSettings()
  return '已打开界面设置（统一缩放）'
end)

TheoTown.registerCommand('export', function()
  openExportPage()
  return '已打开数据保存与导出'
end)

TheoTown.registerCommand('settings', function()
  openSettingsHub()
  return '已打开设定设置'
end)

-- 控制台导出：返回完整 JSON 字符串（可复制），并写入全局文件存储槽兜底
TheoTown.registerCommand('econ_export', function()
  return doExport()
end)

-- 控制台导出股民言论独立 JSON：言论库 + 弹幕/评论模式，可复制另存为 .json 文件
TheoTown.registerCommand('econ_chatter', function()
  return saveChatterStore(loadChatterStore())
end)

-- 控制台导出摘要：仅输出关键统计，便于快速核对
TheoTown.registerCommand('econ_export_summary', function()
  local st = getStore()
  return string.format('城市=%s 公司=%d 历史=%d月 缩放=%.0f%%',
    (City.getName and City.getName() or ''), #(st.companies or {}),
    #(st.history and st.history.GDP or {}), getUiScale() * 100)
end)
{...}, color={r,g,b}, on=true}, ... }
-- labels = X 轴刻度文字表；period 仅用于选择 X 轴标签密度
local function drawMultiLineChart(x, y, w, h, lines, labels)
  local white = {255, 255, 255}
  Drawing.setClipping(x, y, w, h)
  Drawing.setColor(white[1], white[2], white[3])
  Drawing.drawRect(x, y, w, h)

  local L, R, T, B = 48, 12, 16, 30          -- 四边距，留出坐标轴空间
  local pw, ph = w - L - R, h - T - B
  if pw <= 0 or ph <= 0 then
    Drawing.resetClipping(); Drawing.reset(); return
  end

  -- Y 轴网格与刻度（0..100 归一化百分比）
  Drawing.setColor(236, 239, 243)
  for i = 0, 4 do
    local gy = y + T + ph * i / 4
    Drawing.drawRect(x + L, gy, pw, 1)
  end
  Drawing.setColor(154, 166, 177)
  for i = 0, 4 do
    local gy = y + T + ph * i / 4
    Drawing.drawText(tostring(100 - i * 25), x + L - 8, gy - 6)
  end

  -- X 轴基线
  Drawing.setColor(214, 220, 227)
  Drawing.drawRect(x + L, y + T, 1, ph)
  Drawing.drawRect(x + L, y + T + ph, pw, 1)
  if labels then
    for i = 1, #labels do
      local lx = x + L + pw * (i - 0.5) / #labels
      Drawing.drawText(labels[i], lx - 8, y + T + ph + 8)
    end
  end

  -- 各折线：在自身 [min,max] 内归一化到绘图区，实现共轴叠加
  for _, ln in ipairs(lines) do
    if ln.on and ln.data and #ln.data >= 2 then
      local mn, mx = math.huge, -math.huge
      for i = 1, #ln.data do
        local v = num(ln.data[i])
        if v < mn then mn = v end
        if v > mx then mx = v end
      end
      local span = (mx - mn)
      if span < 1e-9 then span = 1 end
      local n = #ln.data
      local px, py = nil, nil
      Drawing.setColor(ln.color[1], ln.color[2], ln.color[3])
      for i = 1, n do
        local cx = x + L + pw * (i - 0.5) / n
        local cy = y + T + ph - (ln.data[i] - mn) / span * (ph - 8) - 4
        if px then Drawing.drawLine(px, py, cx, cy, 2) end
        px, py = cx, cy
      end
      -- 数据点
      for i = 1, n do
        local cx = x + L + pw * (i - 0.5) / n
        local cy = y + T + ph - (ln.data[i] - mn) / span * (ph - 8) - 4
        Drawing.drawRect(cx - 2, cy - 2, 4, 4)
      end
    end
  end
  Drawing.resetClipping()
  Drawing.reset()
end

-- K 线图：蜡烛(实体) + 影线 + 成交量柱 + MA5/MA10 均线
-- bars = { {o=开, h=高, l=低, c=收, v=量}, ... }；按中国习惯 涨红跌绿
local function drawCandlestick(x, y, w, h, bars)
  Drawing.setClipping(x, y, w, h)
  Drawing.setColor(255, 255, 255)
  Drawing.drawRect(x, y, w, h)
  if not bars or #bars < 1 then
    Drawing.resetClipping(); Drawing.reset(); return
  end

  local L, R, T, foot = 40, 8, 8, 14
  local volH, gap = 42, 12
  local priceH = h - T - volH - gap - foot
  local pw = w - L - R
  if pw <= 0 or priceH <= 0 then
    Drawing.resetClipping(); Drawing.reset(); return
  end

  -- 价格范围
  local mn, mx = math.huge, -math.huge
  for _, b in ipairs(bars) do
    local lo, hi = num(b.l), num(b.h)
    if lo < mn then mn = lo end
    if hi > mx then mx = hi end
  end
  local pad = (mx - mn) * 0.06
  mn, mx = mn - pad, mx + pad
  local span = mx - mn
  if span < 1e-9 then span = 1 end
  local function Y(v) return y + T + priceH - (v - mn) / span * priceH end

  -- 网格 + 价格刻度
  Drawing.setColor(238, 241, 244)
  for i = 0, 4 do
    Drawing.drawRect(x + L, y + T + priceH * i / 4, pw, 1)
  end
  Drawing.setColor(154, 166, 177)
  for i = 0, 4 do
    local label = string.format('%.0f', mx - span * i / 4)
    Drawing.drawText(label, x + L - 6 - #label * 5, y + T + priceH * i / 4 - 5)
  end

  -- 成交量上限
  local maxVol = 1
  for _, b in ipairs(bars) do if num(b.v) > maxVol then maxVol = num(b.v) end end

  local n = #bars
  local step = pw / n
  local bw = math.max(2, step * 0.62)

  -- 均线 MA(p)：收盘价简单移动平均
  local function drawMA(p, color)
    if n < p then return end
    Drawing.setColor(color[1], color[2], color[3])
    local px, py = nil, nil
    for i = p, n do
      local sum = 0
      for k = i - p + 1, i do sum = sum + num(bars[k].c) end
      local avg = sum / p
      local cx = x + L + step * (i - 0.5)
      local cy = Y(avg)
      if px then Drawing.drawLine(px, py, cx, cy, 1) end
      px, py = cx, cy
    end
  end
  drawMA(5, {224,138,46})
  drawMA(10, {139, 92,246})

  -- 蜡烛 + 影线 + 成交量柱
  for i, b in ipairs(bars) do
    local cx = x + L + step * (i - 0.5)
    local up = num(b.c) >= num(b.o)
    local col = up and UP_COLOR or DOWN_COLOR
    Drawing.setColor(col[1], col[2], col[3])
    -- 影线（1px 竖线）
    Drawing.drawRect(cx, Y(num(b.h)), 1, math.max(1, Y(num(b.l)) - Y(num(b.h))))
    -- 实体（矩形）
    local top = Y(math.max(num(b.o), num(b.c)))
    local bot = Y(math.min(num(b.o), num(b.c)))
    Drawing.drawRect(cx - bw/2, top, bw, math.max(1, bot - top))
    -- 成交量柱（半透明用alpha近似：直接用较浅色）
    local vh = num(b.v) / maxVol * volH
    Drawing.setColor(col[1], col[2], col[3])
    Drawing.drawRect(cx - bw/2, y + h - foot - vh, bw, vh)
  end

  -- 图例
  Drawing.setColor(154, 166, 177)
  Drawing.drawText('MA5', x + L, y + h - foot + 2)
  Drawing.setColor(154, 166, 177)
  Drawing.drawText('MA10', x + L + 40, y + h - foot + 2)
  Drawing.resetClipping()
  Drawing.reset()
end

-- 由价格序列生成 K 线 bars（模内模拟：从收盘价推导开高低收与成交量）
local function makeBars(closes)
  local bars = {}
  local prev = closes[1] or 100
  for i, c in ipairs(closes) do
    local o = prev
    local wiggle = math.abs(c) * 0.012
    local hi = math.max(o, c) + wiggle * (0.3 + City.noise(i, 77) * 0.7)
    local lo = math.min(o, c) - wiggle * (0.3 + City.noise(i, 91) * 0.7)
    local vol = 800 + City.noise(i, 53) * 9000
    bars[i] = { o=o, h=hi, l=math.max(0.01, lo), c=c, v=vol }
    prev = c
  end
  return bars
end

-- 需求多段进度条：持有(蓝)/自产(绿)/进口(橙) 堆叠；需求(红)用竖线标记
-- segs = { hold, pro, imp, need }；show = { hold, pro, imp, need } 控制各段显隐
local SEG_COLORS = {
  hold = { 47,111,176},   -- 持有：蓝
  need = {210, 59, 59},   -- 需求：红
  imp  = {224,138, 46},   -- 进口：橙
  pro  = { 31,138, 72},   -- 自产：绿
}
local function drawDemandBar(x, y, w, h, segs, show, zoomIdx)
  Drawing.setClipping(x, y, w, h)
  -- 底槽
  Drawing.setColor(237, 240, 243)
  Drawing.drawRect(x, y + h/2 - 6, w, 12)
  local hold, pro, imp, need = num(segs.hold), num(segs.pro), num(segs.imp), num(segs.need)
  -- 缩放档位越大，数值轴上限越小＝条越长（放大局部差异）
  local factor = ZOOM_LEVELS[zoomIdx or 1]
  local max = math.max(need, hold + imp, 1) / factor
  if max < 1 then max = 1 end

  -- 堆叠段：持有 → 自产 → 进口
  local cx = x
  local stack = {
    {key='hold', v=hold},
    {key='pro',  v=pro},
    {key='imp',  v=imp},
  }
  for _, s in ipairs(stack) do
    if show[s.key] then
      local bw = s.v / max * w
      local col = SEG_COLORS[s.key]
      Drawing.setColor(col[1], col[2], col[3])
      Drawing.drawRect(cx, y + h/2 - 6, bw, 12)
      cx = cx + bw
    end
  end
  -- 需求标记线（红色竖线）
  if show.need then
    local nx = x + need / max * w
    local col = SEG_COLORS.need
    Drawing.setColor(col[1], col[2], col[3])
    Drawing.drawRect(nx - 1, y + h/2 - 8, 2, 16)
  end
  Drawing.resetClipping()
  Drawing.reset()
end

-- 缩放取数（第 -5 条通用）：zoomIdx 越大显示的数据点越少＝越放大细节；
-- 返回序列末尾的一段，长度 = ceil(#arr / 档位倍率)，保证至少 2 点。
local function zoomWindow(arr, zoomIdx)
  if not arr or #arr == 0 then return {} end
  local factor = ZOOM_LEVELS[zoomClamp(zoomIdx)]
  local want = math.ceil(#arr / factor)
  if want < 2 then want = 2 end
  if want >= #arr then return arr end
  local out, first = {}, #arr - want + 1
  for i = first, #arr do out[#out + 1] = arr[i] end
  return out
end

-- X 轴标签：按可见点数生成 -n..-1（相对月份）
local function relativeLabels(n)
  local labels = {}
  local step = math.max(1, math.floor(n / 6))
  for i = 1, n do
    if (i - 1) % step == 0 or i == n then
      labels[i] = (i == n) and '今' or ('-' .. tostring(n - i))
    else
      labels[i] = ''
    end
  end
  return labels
end

local function fmtValue(key, v)
  if key == 'GDP' then
    return '¤ ' .. TheoTown.formatNumber(v, false, true)
  elseif key == 'CPI' or key == 'PPI' then
    return string.format('%.1f', v)
  elseif key == 'GINI' then
    return string.format('%.2f', v)
  elseif key == 'PCI' or key == 'MED' then
    return '¤ ' .. TheoTown.formatNumber(v, false, true)
  elseif key == 'UNE' or key == 'EMP' then
    return string.format('%.1f%%', v * 100)
  end
  return tostring(v)
end

--------------------------------------------------------------------------------
-- 2b. 可拖动窗口（Mac 风格）：替代 GUI.createDialog
--     返回一个仿 dialog 对象：{ window, content, close, onClose }
--     content 尺寸与原生对话框一致（默认 772x510），因此各页面组件坐标无需改动。
--------------------------------------------------------------------------------

local WIN_TITLE_H = 36   -- 标题栏高度（窗口总高 = h + 此值，会随缩放）

-- 缩放代理：把 GUI 容器包装一层，拦截 addXxx 的坐标与尺寸参数，按当前
-- uiScale 等比缩放后转发给真实对象；其余方法原样转发。这样 11 个页面里
-- 上百个硬编码坐标无需改动即可统一缩放。真实对象始终由闭包持有，保证
-- 回调（onClick/onDraw 等）里的 self 仍是有效的原生 GUI 对象。
local ADD_METHODS = {
  addPanel=true, addCanvas=true, addButton=true, addLabel=true,
  addListBox=true, addSlider=true, addTextField=true, addIcon=true,
  addLayout=true, addTextFrame=true,
}
local function wrapScaled(real, scale)
  if not real then return real end
  local proxy = {}
  return setmetatable(proxy, {
    __index = function(_, k)
      local value = real[k]
      if ADD_METHODS[k] and type(value) == 'function' then
        return function(_, a)
          a = a or {}
          local s = {}
          for key, v in pairs(a) do
            if key == 'x' or key == 'y' or key == 'width' or key == 'height' then
              s[key] = v * scale
            else
              s[key] = v
            end
          end
          -- 递归包装子组件：行内 addLabel/addButton/addCanvas 的坐标同样缩放
          return wrapScaled(value(real, s), scale)
        end
      end
      if type(value) == 'function' then
        return function(_, ...) return value(real, ...) end
      end
      return value
    end,
    __newindex = function(_, k, v) real[k] = v end,
  })
end

local function createDraggableWindow(args)
  args = args or {}
  local scale = getUiScale()
  local w = math.floor((args.width or 772) * scale)
  local h = math.floor((args.height or 510) * scale)
  local th = math.floor(WIN_TITLE_H * scale)
  local title = args.title or ''
  local root = GUI.getRoot()

  -- 默认居中偏上，避开左侧工具栏
  local sw = root.getWidth and root:getWidth() or 1024
  local sh = root.getHeight and root:getHeight() or 576
  local px = math.floor((sw - w) / 2)
  local py = math.floor((sh - (h + th)) / 2)
  if px < 8 then px = 8 end
  if py < 8 then py = 8 end

  local win = root:addPanel{ x=px, y=py, width=w, height=h + th }
  local content = win:addPanel{ x=0, y=th, width=w, height=h }

  local obj = { window=win, content=wrapScaled(content, scale), onClose=args.onClose }
  local closed = false
  local function doClose()
    if closed then return end
    closed = true
    if obj.onClose then obj.onClose() end
    if win:isValid() then win:delete() end
  end
  obj.close = doClose

  -- 标题栏：自绘 Mac 风格三色圆点 + 标题；onUpdate 用触点位移拖动窗口
  win:addCanvas{
    x=0, y=0, width=w, height=th,
    onDraw = function(self, x, y, cw, ch)
      Drawing.setClipping(x, y, cw, ch)
      Drawing.setColor(38, 44, 56)
      Drawing.drawRect(x, y, cw, ch)
      Drawing.setColor(72, 82, 98)
      Drawing.drawRect(x, y + ch - 1, cw, 1)
      local cy = y + ch / 2
      local d = 12 * scale                 -- 圆点直径随缩放
      local gap = 20 * scale
      Drawing.setColor(237, 106, 94)  Drawing.drawCircle(x+16*scale, cy-d/2, d, d, 1)
      Drawing.setColor(245, 191, 79)  Drawing.drawCircle(x+16*scale+gap, cy-d/2, d, d, 1)
      Drawing.setColor(102, 194, 102) Drawing.drawCircle(x+16*scale+gap*2, cy-d/2, d, d, 1)
      Drawing.setColor(235, 235, 235)
      Drawing.drawText(title, x + 80 * scale, cy - d/2)
      Drawing.resetClipping()
      Drawing.reset()
    end,
    onUpdate = function(self)
      local tx, ty, fx, fy, sx, sy, time = self:getTouchPoint()
      if not time then return end   -- 无触点时不移动
      px = px + sx
      py = py + sy
      if px < 0 then px = 0 end
      if py < 0 then py = 0 end
      win:setPosition(px, py)
    end,
  }

  -- 红点：点击关闭窗口（坐标随缩放）
  win:addButton{
    x=10*scale, y=(th-12*scale)/2, width=12*scale, height=12*scale,
    text='', onClick=doClose,
  }

  return obj
end

--------------------------------------------------------------------------------
-- 3. UI：统计指标列表页
--    对话框尺寸 772 x 510；以下坐标相对 dialog.content（= HTML 坐标 - 126,44）
--------------------------------------------------------------------------------

local statsDialog = nil

local function openStatsList()
  if statsDialog and statsDialog.content and statsDialog.content:isValid() then
    return
  end

  local st = getStore()
  computeIndicators()

  local dlg = createDraggableWindow{
    icon      = Icon.SETTINGS,
    title     = '统计指标',
    width     = 772,
    height    = 510,
    closeable = true,
    pause     = false,
    onClose   = function() statsDialog = nil end,
  }
  statsDialog = dlg
  local c = dlg.content

  -- 标题 Label
  local title = c:addLabel{ x=14, y=10, width=320, height=30, text='统计指标' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 说明：单图多指数叠加
  c:addLabel{ x=14, y=42, width=740, height=20,
              text='一张图表叠加多个指数 · 点击指标开关显隐 · 各指数按自身区间归一化' }

  -- 图表缩放档位（闭包内共享，onDraw 每帧读取，无需手动重绘）
  local statsZoom = 1

  -- 指标开关：METRICS 8 项，两行每行 4 个；色块 + 名称 + 开关
  local toggles = {}
  for i, m in ipairs(METRICS) do
    local col = (i - 1) % 4
    local rowi = math.floor((i - 1) / 4)
    local bx = 14 + col * 185
    local by = 68 + rowi * 40
    local color = m.color
    -- 色块
    c:addCanvas{
      x=bx, y=by+6, width=12, height=12,
      onDraw = function(self, rx, ry, rw, rh)
        Drawing.setColor(color[1], color[2], color[3]); Drawing.drawRect(rx, ry, rw, rh)
        Drawing.reset()
      end,
    }
    -- 指标名 + 当前值
    c:addLabel{ x=bx+16, y=by, width=100, height=16,
                text=m.name .. '  ' .. fmtValue(m.key, num(st.indicators[m.key])) }
    -- 开关按钮（toggle）
    local visible = st.settings.visible
    toggles[m.key] = c:addButton{
      x=bx+126, y=by-2, width=52, height=22,
      text = visible[m.key] and '开' or '关',
      isPressed = function() return visible[m.key] end,
      onClick = function(self)
        visible[m.key] = not visible[m.key]
        self:setText(visible[m.key] and '开' or '关')
      end,
    }
  end

  -- 叠加图表 Canvas：一图多折线，复用 drawMultiLineChart
  c:addCanvas{
    x=14, y=152, width=744, height=286,
    onDraw = function(self, gx, gy, gw, gh)
      local lines = {}
      for _, m in ipairs(METRICS) do
        if st.settings.visible[m.key] then
          lines[#lines + 1] = {
            data = zoomWindow(st.history[m.key], statsZoom),
            color = m.color, on = true,
          }
        end
      end
      local sample = zoomWindow(st.history.GDP, statsZoom)
      drawMultiLineChart(gx, gy, gw, gh, lines, relativeLabels(#sample))
    end,
  }

  -- 缩放控制：－ / ＋ / 倍率（第 -5 条）
  local zoomLbl = c:addLabel{ x=250, y=446, width=80, height=30,
                              text='缩放 ×' .. ZOOM_LEVELS[statsZoom] }
  local function applyZoom(delta)
    statsZoom = zoomClamp(statsZoom + delta)
    zoomLbl:setText('缩放 ×' .. ZOOM_LEVELS[statsZoom])
  end
  c:addButton{ x=14, y=444, width=54, height=34, text='－',
               onClick=function() applyZoom(-1) end }
  c:addButton{ x=74, y=444, width=54, height=34, text='＋',
               onClick=function() applyZoom(1) end }

  -- 全选 / 全不选
  c:addButton{ x=340, y=444, width=90, height=34, text='全选',
    onClick=function()
      for _, m in ipairs(METRICS) do st.settings.visible[m.key] = true; toggles[m.key]:setText('开') end
    end }
  c:addButton{ x=436, y=444, width=90, height=34, text='全不选',
    onClick=function()
      for _, m in ipairs(METRICS) do st.settings.visible[m.key] = false; toggles[m.key]:setText('关') end
    end }

  -- 返回
  c:addButton{ x=638, y=444, width=120, height=34, text='返回',
               onClick=function() dlg.close() end }
end

--------------------------------------------------------------------------------
-- 3b. UI：GDP / CPI / PPI 叠加图表页
--     对话框尺寸 772 x 510；坐标相对 dialog.content（= HTML 坐标 - 126,44）
--------------------------------------------------------------------------------

local chartDialog = nil
local chartPeriod = 'month'   -- month / quarter / year，控件内部状态（不持久化到存档）
local chartZoom   = 1         -- 图表缩放档位（第 -5 条）

-- 根据周期返回 X 轴标签表
local function chartLabels()
  if chartPeriod == 'quarter' then
    return {'Q1','Q2','Q3','Q4'}
  elseif chartPeriod == 'year' then
    return {'前4年','前3年','前2年','去年'}
  end
  return {'1月','2月','3月','4月','5月','6月','7月','8月','9月','10月','11月','12月'}
end

-- 根据周期对历史序列抽稀
local function sliceForPeriod(arr)
  local n = #arr
  if n == 0 then return {} end
  if chartPeriod == 'month' then return arr end
  local target = (chartPeriod == 'quarter') and 4 or 4
  if n <= target then return arr end
  local out = {}
  for i = 1, target do
    out[i] = arr[math.floor(i * n / target)]
  end
  return out
end

local function openChartPage()
  if chartDialog and chartDialog.content and chartDialog.content:isValid() then
    return
  end
  local st = getStore()
  computeIndicators()

  local dlg = createDraggableWindow{
    icon      = Icon.SETTINGS,
    title     = '经济指标走势',
    width     = 772,
    height    = 510,
    closeable = true,
    pause     = false,
    onClose   = function() chartDialog = nil end,
  }
  chartDialog = dlg
  local c = dlg.content

  -- 标题 Label：HTML (140,56,320,32) -> (14,12,320,32)
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text='经济指标走势' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 图表状态：图例开关 + 当前周期（闭包内共享，Canvas onDraw 读取）
  local chartState = {
    GDP = st.settings.showGdpChart ~= false,
    CPI = st.settings.showCpi,
    PPI = st.settings.showPpi,
  }

  -- 图例开关：HTML (140,98,130,30)/(280,..)/(420,..) -> (14,54)/(154,54)/(294,54)
  local legendMeta = {
    {key='GDP', x=14,  color=METRICS[1].color},
    {key='CPI', x=154, color=METRICS[2].color},
    {key='PPI', x=294, color=METRICS[3].color},
  }
  local legendBtns = {}
  for _, lm in ipairs(legendMeta) do
    local b = c:addButton{
      x=lm.x, y=54, width=130, height=30,
      text=lm.key,
      isPressed=function() return chartState[lm.key] end,
      onClick=function(self)
        chartState[lm.key] = not chartState[lm.key]
        if lm.key == 'GDP' then st.settings.showGdpChart = chartState[lm.key] end
      end,
    }
    legendBtns[lm.key] = b
  end

  -- 叠加图表 Canvas：HTML (140,138,744,318) -> (14,94,744,318)
  c:addCanvas{
    x=14, y=94, width=744, height=318,
    onDraw = function(self, cx, cy, cw, ch)
      local lines = {
        {key='GDP', data=zoomWindow(sliceForPeriod(st.history.GDP), chartZoom), color=METRICS[1].color, on=chartState.GDP},
        {key='CPI', data=zoomWindow(sliceForPeriod(st.history.CPI), chartZoom), color=METRICS[2].color, on=chartState.CPI},
        {key='PPI', data=zoomWindow(sliceForPeriod(st.history.PPI), chartZoom), color=METRICS[3].color, on=chartState.PPI},
      }
      local base = zoomWindow(st.history.GDP, chartZoom)
      drawMultiLineChart(cx, cy, cw, ch, lines, relativeLabels(#base))
    end,
  }

  -- 周期切换：三个按钮（HTML x=140 起，间距 76）-> 相对 14,90,166；y = 424
  local periodBtns = {}
  local periodDefs = {
    {key='month',   x=14,  text='月'},
    {key='quarter', x=90,  text='季'},
    {key='year',    x=166, text='年'},
  }
  for _, pd in ipairs(periodDefs) do
    local b = c:addButton{
      x=pd.x, y=424, width=76, height=34, text=pd.text,
      isPressed=function() return chartPeriod == pd.key end,
      onClick=function() chartPeriod = pd.key end,
    }
    periodBtns[pd.key] = b
  end

  -- 缩放控制（第 -5 条）：－ / ＋ / 倍率，位于周期按钮右侧
  local zoomLbl = c:addLabel{ x=362, y=424, width=90, height=34,
                              text='缩放 ×' .. ZOOM_LEVELS[chartZoom] }
  local function applyZoom(delta)
    chartZoom = zoomClamp(chartZoom + delta)
    zoomLbl:setText('缩放 ×' .. ZOOM_LEVELS[chartZoom])
  end
  c:addButton{ x=258, y=424, width=48, height=34, text='－',
               onClick=function() applyZoom(-1) end }
  c:addButton{ x=308, y=424, width=48, height=34, text='＋',
               onClick=function() applyZoom(1) end }

  -- 返回 Button：HTML (764,468,120,34) -> (638,424,120,34)
  c:addButton{
    x=638, y=424, width=120, height=34, text='返回',
    onClick=function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3c. 公司系统：数据结构 + 公司列表页
--     对话框尺寸 772 x 510；坐标相对 dialog.content（= HTML 坐标 - 126,44）
--     颜色遵循中国习惯：涨=红、跌=绿
--------------------------------------------------------------------------------

-- 前向声明：公司详情页（供列表页「详情箭头」按钮引用）
local openCompanyDetail

-- 前向声明：关系网络页（供公司详情页底部「关系网络」按钮引用；第 -3 条）
local openNetworkPage

-- 前向声明：公司诞生三条件判定 / 建筑绑定（实现位于需求系统之后，避免前向依赖）
-- 三条件：人口 > 0、市场需求 > 0、就业需求 > 0；缺一不可，否则不诞生公司。
local canCreateCompany            -- function() -> boolean
local listBindableBuildings       -- function() -> { {x=..,y=..,type=..}, ... }
local pickFreeBuilding            -- function(st) -> building or nil

-- 建筑枚举：遍历全城建筑，挑出可绑定公司的商业/工业建筑坐标（官方只读 API）。
-- 一栋建筑只能绑定一家公司；返回所有候选，由 pickFreeBuilding 过滤已占用者。
listBindableBuildings = function()
  local out = {}
  if not (City.countBuildings and City.getBuilding) then return out end
  local ok, count = pcall(City.countBuildings)
  if not ok or type(count) ~= 'number' then return out end
  local seen = {}
  for i = 1, count do
    local ok2, x, y = pcall(City.getBuilding, i)
    if ok2 and type(x) == 'number' and type(y) == 'number' then
      local key = x .. ',' .. y
      if not seen[key] then
        seen[key] = true
        local btype = nil
        local d = Tile and Tile.getBuildingDraft and Tile.getBuildingDraft(x, y)
        if d then
          local ok3, isC = pcall(function() return d:isCommercial() end)
          local ok4, isI = pcall(function() return d:isIndustrial() end)
          if ok3 and isC then btype = '商业'
          elseif ok4 and isI then btype = '工业' end
        end
        if btype then out[#out + 1] = { x=x, y=y, type=btype } end
      end
    end
  end
  return out
end

-- 取一栋尚未绑定公司的建筑：按公司已有 building 坐标排除占用者
pickFreeBuilding = function(st)
  local used = {}
  for _, co in ipairs(st.companies) do
    if co.building and co.building.x and co.building.y then
      used[co.building.x .. ',' .. co.building.y] = true
    end
  end
  for _, b in ipairs(listBindableBuildings()) do
    if not used[b.x .. ',' .. b.y] then return b end
  end
  return nil
end

local INDUSTRIES = {'科技','制造','商业','金融','能源','服务','物流','文化','建筑','农业'}
local NAME_A = {'蓝港','大河','阳光','金城','绿源','悦生活','远航','云顶','磐石','丰年',
                '新星','长风','海纳','星辰','宏图'}
local NAME_B = {'科技','制造','商业','金融','能源','服务','物流','传媒','建筑','农业',
                '实业','集团','控股','网络','发展'}

-- 公司「自动成立」的初始种子：读取城市商业/工业岗位规模决定公司数量与体量
-- 后续模块 8 的 tick 决策在此结构上做贷款/融资/收购/上市/破产
-- 商业 + 办公岗位总量（TheoTown 的办公区 = 高等级商业区，用 getCommercialJobs 分级读取）
local function commercialJobs()
  return num(City.getCommercialJobs(0)) + num(City.getCommercialJobs(1)) + num(City.getCommercialJobs(2))
end

-- 造一家公司（供首次初始化与月度扩张复用）
-- building 必填：每家公司绑定一栋真实建筑；industry 优先按建筑类型归类
local function makeCompany(st, seed, building)
  st.companySeq = st.companySeq + 1
  local name = NAME_A[(seed % #NAME_A) + 1] .. NAME_B[((seed * 7) % #NAME_B) + 1]
  local industry
  if building and building.type == '工业' then
    industry = ({'制造','能源','建筑','农业'})[(seed % 4) + 1]
  elseif building and building.type == '商业' then
    industry = ({'商业','金融','物流','服务','文化'})[(seed % 5) + 1]
  else
    industry = INDUSTRIES[((seed * 3) % #INDUSTRIES) + 1]
  end
  local n  = City.noise(seed * 0.61, 11)
  local rev = math.floor(20000 + n * 200000)
  local profitPct = (City.noise(seed * 0.33, 23) - 0.45) * 40   -- 约 -18% ~ +22%
  local staffN = math.floor(50 + City.noise(seed * 0.77, 31) * 900)
  local hist = {}
  for k = 1, 16 do
    hist[k] = profitPct + (City.noise(seed + k * 0.29, 41) - 0.5) * 8
  end
  return {
    id           = string.format('co_%04d', st.companySeq),
    name         = name,
    industry     = industry,
    owner        = (seed % 3 == 0) and 1 or 0,        -- 0=玩家 1=AI
    shareholders = { {name='创始人', pct=51}, {name='公众', pct=49} },
    staff        = staffN,
    building     = building and { x=building.x, y=building.y, type=building.type } or nil,  -- 一家公司绑定一栋建筑
    finance      = {
      revenue = rev,
      cost    = math.floor(rev * (1 - profitPct / 100)),
      profit  = profitPct,
      equity  = rev * 3,
      debt    = math.floor(rev * 0.5),
    },
    history   = { profit = hist },
    favorite  = false,
    relations = {},
    listed    = false, price = 0, shares = 1000,       -- 模块三/六 证券市场预留
    status    = 'active',                              -- active / bankrupt / acquired
    seed      = seed,
  }
end

-- 公司诞生三条件（缺一不可）：
--   1) 人口 > 0；2) 市场需求 > 0（存在未满足的需求缺口）；3) 就业需求 > 0（商业/工业岗位 > 0）
-- 市场需求用 st.demand 中「need > hold」判定；就业需求用岗位总量判定。
-- 满足三条件只是必要前提，真正诞生还需要有一栋空闲建筑可绑定（一家公司绑定一栋建筑）。
canCreateCompany = function(st)
  st = st or getStore()
  if totalPopulation() <= 0 then return false end             -- 条件1：人口
  local jobs = commercialJobs() +
      num(City.getIndustrialJobs(0)) + num(City.getIndustrialJobs(1)) + num(City.getIndustrialJobs(2))
  if jobs <= 0 then return false end                          -- 条件3：就业需求
  local hasMarketNeed = false                                 -- 条件2：市场需求
  for _, byGood in pairs(st.demand or {}) do
    if type(byGood) == 'table' then
      for _, d in pairs(byGood) do
        if type(d) == 'table' and num(d.need) > num(d.hold) + 1e-9 then
          hasMarketNeed = true; break
        end
      end
    end
    if hasMarketNeed then break end
  end
  return hasMarketNeed
end

-- 首次进入城市：按现有商业/工业岗位规模播下种子公司，并记录岗位基准
-- 三条件缺一不可；每家公司绑定一栋空闲建筑，无空闲建筑则不诞生。
local function ensureCompanies()
  local st = getStore()
  if st.jobBaseline == nil then st.jobBaseline = commercialJobs() end
  if #st.companies > 0 then return end
  if not canCreateCompany(st) then return end   -- 三条件任一不满足：不诞生公司
  local jobs = commercialJobs() +
      num(City.getIndustrialJobs(0)) + num(City.getIndustrialJobs(1)) + num(City.getIndustrialJobs(2))
  local count = clamp(math.floor(jobs / 120) + 3, 1, 12)
  for _ = 1, count do
    local b = pickFreeBuilding(st)
    if not b then break end                    -- 无空闲建筑：停止建公司
    st.companies[#st.companies + 1] = makeCompany(st, st.companySeq + 1, b)
  end
  rebalanceStaff(st)   -- 第 -1 条：员工总数与地图劳动年龄人口匹配
end

-- 建议-1：公司跟随商业区/办公区创建——每月检测商业岗位增量，按增量新设公司。
-- 三条件缺一不可；每家公司绑定一栋空闲建筑。
local function syncCompaniesWithZones()
  local st = getStore()
  if st.jobBaseline == nil then st.jobBaseline = commercialJobs() end
  local nowJobs = commercialJobs()
  local delta = nowJobs - st.jobBaseline
  if delta >= 120 and #st.companies < 24 and canCreateCompany(st) then
    local add = math.min(math.floor(delta / 120), 24 - #st.companies)
    for _ = 1, add do
      local b = pickFreeBuilding(st)
      if not b then break end                  -- 无空闲建筑：停止
      local co = makeCompany(st, st.companySeq + 1 + math.floor(nowJobs), b)
      st.companies[#st.companies + 1] = co
      logEvent(st, string.format('商业/办公区扩张，%s 成立于 (%d,%d)', co.name, b.x, b.y))
    end
    st.jobBaseline = nowJobs
    rebalanceStaff(st)
  elseif delta < 0 then
    st.jobBaseline = nowJobs
  end
  rebalanceStaff(st)
end

-- 通过 id 查找公司（返回索引与公司对象）
local function findCompany(id)
  local st = getStore()
  for i, co in ipairs(st.companies) do
    if co.id == id then return i, co end
  end
  return nil, nil
end

-- 模块三：初始化证券市场数据（在公司数据基础上派生，不修改公司财务）
-- 每家"上市公司"生成 40 日收盘价序列、开盘价、估值、涨跌幅、股民言论
local function ensureSecurities()
  local st = getStore()
  for _, co in ipairs(st.companies) do
    -- 约一半公司默认上市：用 seed 与行业稳定性决定（模内模拟）
    if co.listed == nil then
      co.listed = (co.seed % 2 == 1)
    end
    if co.listed then
      if not co.price or co.price <= 0 then
        local base = 40 + City.noise(co.seed, 13) * 180   -- 40 ~ 220
        co.price = math.floor(base * 100) / 100
      end
      co.shares = co.shares or 1000
      -- 40 日价格历史（收盘价）：以当前价为终点反向生成
      if not co.closes or #co.closes < 2 then
        co.closes = {}
        local p = co.price * (1 - 0.05)
        for k = 1, 40 do
          p = math.max(1, p * (1 + (City.noise(co.seed * 40 + k, 29) - 0.48) * 0.05))
          co.closes[k] = math.floor(p * 100) / 100
        end
        co.closes[40] = co.price
      end
      -- 开盘价 / 估值 / 涨跌幅
      co.openPrice = co.openPrice or math.floor(co.closes[#co.closes - 1] * 100) / 100
      co.valuation = co.valuation or math.floor(co.price * co.shares * 1.1)
      co.changePct = (co.price - co.openPrice) / math.max(co.openPrice, 1) * 100
      -- 股民言论种子
      if not st.chatter[co.id] then
        st.chatter[co.id] = {
          '量能不错，继续持有！',
          '感觉要回调了，先减仓观望',
          '基本面稳健，长期看好',
          '杠杆别开太高，注意风险',
          '今天开盘就冲，爽',
        }
      end
    end
  end
end

-- 取某公司的 K 线 bars
local function companyBars(co)
  return makeBars(co.closes or { co.price or 100 })
end

local companyDialog       = nil
local companyFilterFav    = false
local selectedCompanyId   = nil

local function openCompanyList()
  if companyDialog and companyDialog.content and companyDialog.content:isValid() then
    return
  end
  ensureCompanies()
  local st = getStore()

  local dlg = createDraggableWindow{
    icon      = Icon.SETTINGS,
    title     = '公司列表',
    width     = 772,
    height    = 510,
    closeable = true,
    pause     = false,
    onClose   = function() companyDialog = nil end,
  }
  companyDialog = dlg
  local c = dlg.content

  -- 标题 Label：HTML (140,56,300,32) -> (14,12,300,32)
  local title = c:addLabel{ x=14, y=12, width=300, height=32, text='公司列表' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 统计 Label：HTML (140,92,300,22) -> (14,48,300,22)
  local subtitle = c:addLabel{ x=14, y=48, width=300, height=22 }
  local function refreshSubtitle()
    subtitle:setText('共 ' .. #st.companies .. ' 家公司 · 存档于本市')
  end
  refreshSubtitle()

  -- 前向声明：列表重建函数（供下方新增/删除/收藏按钮的 onClick 引用）
  local rebuildCompanyRows

  -- 新增 Button：HTML (560,56,100,36) -> (434,12,100,36)
  c:addButton{
    x=434, y=12, width=100, height=36, text='＋ 新增',
    onClick = function()
      -- 公司诞生三条件（人口>0 / 市场需求>0 / 就业需求>0）缺一不可
      if not canCreateCompany(st) then
        Debug.toast('暂不能成立公司：需人口、市场需求、就业需求同时大于 0')
        return
      end
      local b = pickFreeBuilding(st)   -- 一家公司绑定一栋建筑
      if not b then
        Debug.toast('暂无空闲的商业/工业建筑可供绑定')
        return
      end
      st.companySeq = st.companySeq + 1
      local seed = st.companySeq
      local profitPct = (City.noise(seed * 0.33, 23) - 0.45) * 40
      st.companies[#st.companies + 1] = {
        id=string.format('co_%04d', seed),
        name='新公司 ' .. seed,
        industry=INDUSTRIES[(seed % #INDUSTRIES) + 1],
        owner=0,
        shareholders={ {name='创始人', pct=100} },
        staff=20, building={ x=b.x, y=b.y, type=b.type },
        finance={ revenue=10000, cost=math.floor(10000*(1-profitPct/100)),
                  profit=profitPct, equity=30000, debt=5000 },
        history={ profit={ [1]=profitPct } },
        favorite=false, relations={}, listed=false, price=0, shares=1000,
        status='active', seed=seed,
      }
      rebalanceStaff(st)   -- 新增公司后按人口重新配平全体员工
      rebuildCompanyRows()
    end,
  }

  -- 删除 Button：HTML (668,56,100,36) -> (542,12,100,36)
  c:addButton{
    x=542, y=12, width=100, height=36, text='－ 删除',
    onClick = function()
      if not selectedCompanyId then return end
      local idx = findCompany(selectedCompanyId)
      if idx then
        table.remove(st.companies, idx)
        selectedCompanyId = nil
        rebuildCompanyRows()
      end
    end,
  }

  -- 仅看收藏 Button：HTML (776,56,110,36) -> (650,12,110,36)
  c:addButton{
    x=650, y=12, width=110, height=36, text='★ 仅收藏',
    isPressed = function() return companyFilterFav end,
    onClick = function() companyFilterFav = not companyFilterFav; rebuildCompanyRows() end,
  }

  -- 公司 ListBox：HTML (140,118,744,360) -> (14,74,744,360)
  local list = c:addListBox{ x=14, y=74, width=744, height=360 }
  local rowRefs = {}

  -- 重建列表：逐行 delete 后重新 addCanvas（ListBox 无专用 clear/refresh）
  rebuildCompanyRows = function()
    for _, r in ipairs(rowRefs) do r:delete() end
    rowRefs = {}
    refreshSubtitle()
    for _, co in ipairs(st.companies) do
      if (not companyFilterFav) or co.favorite then
        local up = num(co.finance.profit) >= 0
        local profitColor = up and UP_COLOR or DOWN_COLOR
        local sign = up and '+' or ''
        local row = list:addCanvas{
          height = 46,
          onDraw = function(self, rx, ry, rw, rh)
            if co.id == selectedCompanyId then
              Drawing.setColor(232, 241, 255)
            else
              Drawing.setColor(255, 255, 255)
            end
            Drawing.drawRect(rx, ry, rw, rh)
            Drawing.setColor(238, 241, 244)
            Drawing.drawRect(rx, ry + rh - 1, rw, 1)
            Drawing.reset()
          end,
          onClick = function() selectedCompanyId = co.id end,
        }
        rowRefs[#rowRefs + 1] = row

        -- 收藏星标
        row:addButton{
          x=6, y=11, width=26, height=24,
          text = co.favorite and '★' or '☆',
          onClick = function(self)
            co.favorite = not co.favorite
            if companyFilterFav then rebuildCompanyRows()
            else self:setText(co.favorite and '★' or '☆') end
          end,
        }
        -- 公司名（破产加后缀）+ 员工子标题
        row:addLabel{ x=38, y=3, width=170, height=18, text=companyDisplayName(co) }
        local staffLbl = row:addLabel{ x=38, y=22, width=170, height=16,
                                       text=co.staff .. ' 名员工' }
        if Font and Font.SMALL then staffLbl:setFont(Font.SMALL) end
        -- 行业标签（Canvas 自绘底色 + 文字）
        row:addCanvas{
          x=216, y=13, width=56, height=20,
          onDraw = function(self, rx, ry, rw, rh)
            Drawing.setColor(232, 241, 251); Drawing.drawRect(rx, ry, rw, rh)
            Drawing.setColor(47, 111, 176); Drawing.drawText(co.industry, rx + 4, ry + 3)
            Drawing.reset()
          end,
        }
        -- 营收
        row:addLabel{ x=290, y=14, width=110, height=18,
                      text='¤ ' .. TheoTown.formatNumber(num(co.finance.revenue), false, true) }
        -- 利润率（Canvas 自绘，涨红跌绿）
        row:addCanvas{
          x=406, y=15, width=92, height=20,
          onDraw = function(self, rx, ry, rw, rh)
            Drawing.setColor(profitColor[1], profitColor[2], profitColor[3])
            Drawing.drawText(sign .. string.format('%.1f%%', num(co.finance.profit)), rx, ry + 2)
            Drawing.reset()
          end,
        }
        -- 迷你趋势线（复用函数）
        row:addCanvas{
          x=510, y=10, width=86, height=26,
          onDraw = function(self, rx, ry, rw, rh)
            drawSparkline(self, rx, ry, rw, rh, co.history.profit, profitColor)
          end,
        }
        -- 详情箭头：模块四详情页接入点
        row:addButton{
          x=606, y=11, width=30, height=24, text='›',
          onClick = function()
            selectedCompanyId = co.id
            openCompanyDetail(co.id)
          end,
        }
      end
    end
  end
  rebuildCompanyRows()

  -- 返回 Button：HTML (764,490,120,42) -> (638,446,120,42)
  c:addButton{
    x=638, y=446, width=120, height=42, text='返回',
    onClick = function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3d. 公司详情页
--     对话框尺寸 772 x 510；坐标相对 dialog.content（= HTML 坐标 - 126,44）
--     经营趋势 Canvas 复用 drawMultiLineChart；涨红跌绿
--------------------------------------------------------------------------------

local detailDialog = nil

-- 从公司历史利润率派生「营收/利润」两条共轴序列（供经营趋势图）
local function financeSeries(co)
  local profit = co.history and co.history.profit or {}
  local n = math.max(#profit, 2)
  local rev, prof = {}, {}
  local baseRev = num(co.finance.revenue)
  local basePct = num(co.finance.profit)
  for k = 1, n do
    local p = (profit[k] ~= nil) and num(profit[k]) or basePct
    prof[k] = p
    -- 营收以利润率波动做温和缩放，形成与利润不同的第二条曲线
    rev[k] = baseRev * (1 + (p - basePct) / 100)
  end
  return rev, prof
end

-- 打开「修改公司」子对话框：编辑名称 / 行业 / 员工数 / 营收，保存回 st.companies
local function openEditCompany(co, onSaved)
  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='修改公司', width=420, height=320,
    closeable=true, pause=false,
  }
  local c = dlg.content
  local title = c:addLabel{ x=14, y=12, width=300, height=30, text='修改公司资料' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  c:addLabel{ x=14, y=56, width=80, height=22, text='公司名称' }
  local tfName = c:addTextField{ x=104, y=52, width=290, height=24, text=co.name }
  c:addLabel{ x=14, y=96, width=80, height=22, text='所属行业' }
  local tfInd = c:addTextField{ x=104, y=92, width=290, height=24, text=co.industry }
  c:addLabel{ x=14, y=136, width=80, height=22, text='员工人数' }
  local tfStaff = c:addTextField{ x=104, y=132, width=290, height=24, text=tostring(co.staff) }
  c:addLabel{ x=14, y=176, width=80, height=22, text='营业收入' }
  local tfRev = c:addTextField{ x=104, y=172, width=290, height=24,
                                text=tostring(num(co.finance.revenue)) }

  c:addButton{
    x=104, y=232, width=140, height=40, text='保存',
    onClick = function()
      local nm = tfName:getText()
      if nm and nm ~= '' then co.name = nm end
      local ind = tfInd:getText()
      if ind and ind ~= '' then co.industry = ind end
      local sv = tonumber(tfStaff:getText())
      if sv then co.staff = math.max(0, math.floor(sv)) end
      local rv = tonumber(tfRev:getText())
      if rv then
        co.finance.revenue = math.max(0, rv)
        co.finance.cost = math.floor(rv * (1 - num(co.finance.profit) / 100))
        co.finance.equity = math.floor(rv * 3)
        co.finance.debt = math.floor(rv * 0.5)
      end
      local st = getStore()
      rebalanceStaff(st)   -- 手动改动后重新配平，仍以人口为准
      dlg.close()
      if onSaved then onSaved() end
    end,
  }
  c:addButton{
    x=254, y=232, width=140, height=40, text='取消',
    onClick = function() dlg.close() end,
  }
end

openCompanyDetail = function(id)
  if detailDialog and detailDialog.content and detailDialog.content:isValid() then return end
  local _, co = findCompany(id)
  if not co then Debug.toast('公司不存在'); return end

  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='公司详情', width=772, height=510,
    closeable=true, pause=false, onClose=function() detailDialog=nil end,
  }
  detailDialog = dlg
  local c = dlg.content

  -- 公司名 Title（破产加后缀）：HTML (140,56,320,32) -> (14,12,320,32)
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text=companyDisplayName(co) }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 副标题：HTML (140,92,420,22) -> (14,48,420,22)
  local ownerTxt = (co.owner == 0) and '玩家' or ((co.owner == 1) and 'AI' or '国有')
  local statusTxt = (co.status == 'active') and '营业中'
                    or ((co.status == 'bankrupt') and '破产' or '已收购')
  c:addLabel{
    x=14, y=48, width=420, height=22,
    text=co.industry .. ' · ' .. ownerTxt .. ' · ' .. statusTxt .. ' · 员工 ' .. co.staff,
  }

  -- 经营数值 Panel：HTML (140,124,744,96) -> (14,80,744,96)
  -- 3 列 × 2 行，每格 244×45，列距 6，行距 6
  local f = co.finance
  local kpis = {
    { k='营业收入', v='¤ ' .. TheoTown.formatNumber(num(f.revenue), false, true) },
    { k='营业成本', v='¤ ' .. TheoTown.formatNumber(num(f.cost), false, true) },
    { k='净利润率', v=(num(f.profit)>=0 and '+' or '') .. string.format('%.1f%%', num(f.profit)) },
    { k='净资产',   v='¤ ' .. TheoTown.formatNumber(num(f.equity), false, true) },
    { k='负债',     v='¤ ' .. TheoTown.formatNumber(num(f.debt), false, true) },
    { k='员工人数', v=tostring(co.staff) .. ' 人' },
  }
  for idx, kp in ipairs(kpis) do
    local col = (idx - 1) % 3
    local rowi = math.floor((idx - 1) / 3)
    local kx = 14 + col * 250
    local ky = 80 + rowi * 51
    c:addLabel{ x=kx, y=ky, width=140, height=16, text=kp.k }
    if Font and Font.SMALL then
      -- 键名使用小字由 addLabel 默认即可，避免额外依赖
    end
    c:addLabel{ x=kx, y=ky+20, width=240, height=22, text=kp.v }
  end

  -- 经营趋势 Canvas：HTML (143,241,470,230) -> (17,197,470,230)
  c:addCanvas{
    x=17, y=197, width=470, height=230,
    onDraw = function(self, rx, ry, rw, rh)
      local rev, prof = financeSeries(co)
      local up = num(co.finance.profit) >= 0
      local pColor = up and UP_COLOR or DOWN_COLOR
      local lines = {
        { data=rev,  color={47,111,176}, on=true },   -- 营收：蓝
        { data=prof, color=pColor,       on=true },   -- 利润：涨红跌绿
      }
      drawMultiLineChart(rx, ry, rw, rh, lines, {'','近16个月',''})
    end,
  }

  -- 股东结构 Panel：HTML (621,241,262,230) -> (495,197,262,230)
  local holders = co.shareholders or {}
  local shY = 205
  c:addLabel{ x=503, y=shY, width=240, height=20, text='股东结构' }
  for j, sh in ipairs(holders) do
    local ly = shY + 24 + (j - 1) * 44
    c:addLabel{ x=503, y=ly, width=140, height=16, text=tostring(sh.name) }
    c:addLabel{ x=650, y=ly, width=98, height=16, text=tostring(sh.pct) .. '%' }
    local pct = clamp(num(sh.pct) / 100, 0, 1)
    local barColor = (j == 1) and {47,111,176} or {224,138,46}
    c:addCanvas{
      x=503, y=ly+18, width=240, height=10,
      onDraw = function(self, rx, ry, rw, rh)
        Drawing.setColor(237, 240, 243); Drawing.drawRect(rx, ry, rw, rh)
        Drawing.setColor(barColor[1], barColor[2], barColor[3])
        Drawing.drawRect(rx, ry, rw * pct, rh)
        Drawing.reset()
      end,
    }
  end
  -- 元信息
  local listedTxt = co.listed and '是' or '否'
  local priceTxt = co.listed and string.format('%.2f', num(co.price)) or '—'
  local bldTxt = co.building and (co.building.x .. ',' .. co.building.y) or '未关联'
  local metaY = shY + 24 + #holders * 44 + 4
  c:addLabel{ x=503, y=metaY,      width=246, height=16,
              text='行业：'..co.industry..'  持有：'..ownerTxt }
  c:addLabel{ x=503, y=metaY+20,   width=246, height=16,
              text='上市：'..listedTxt..'  股价：'..priceTxt }
  c:addLabel{ x=503, y=metaY+40,   width=246, height=16, text='关联建筑：'..bldTxt }

  -- 修改公司 Button：与关系网络同一行（第 -3 条）
  c:addButton{
    x=14, y=434, width=150, height=40, text='✎ 修改公司',
    onClick = function()
      openEditCompany(co, function()
        -- 关闭旧详情页后重开，以刷新数值（close 会触发 onClose 置空）
        local old = detailDialog
        detailDialog = nil
        if old then old.close() end
        openCompanyDetail(id)
      end)
    end,
  }

  -- 关系网络 Button：详情页底部，以本公司为中心展开（第 -3 条）
  c:addButton{
    x=170, y=434, width=150, height=40, text='◉ 关系网络',
    onClick = function()
      dlg.close()
      openNetworkPage(id)
    end,
  }

  -- 定位到建筑 Button
  c:addButton{
    x=326, y=434, width=180, height=40, text='⌖ 定位到建筑',
    onClick = function()
      if co.building and co.building.x and co.building.y then
        City.setView(co.building.x, co.building.y)
        dlg.close()
      else
        Debug.toast('该公司尚未关联建筑')
      end
    end,
  }

  -- 返回 Button：HTML (764,478,120,40) -> (638,434,120,40)
  c:addButton{
    x=638, y=434, width=120, height=40, text='返回',
    onClick = function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3e. 公司关系网络页
--     对话框尺寸 772 x 510；坐标相对 dialog.content（= HTML 坐标 - 126,44）
--     球状拓扑：以当前公司为中心，Canvas 自绘 3D 径向投影 + 触摸旋转
--     旋转机制：canvas onUpdate 每帧轮询 getTouchPoint() 的 speedX/speedY
--------------------------------------------------------------------------------

local networkDialog = nil

-- 关系网络的中心公司：优先取列表页选中项，否则取第一家公司
local function centerCompanyId()
  local st = getStore()
  if selectedCompanyId then
    local idx = findCompany(selectedCompanyId)
    if idx then return selectedCompanyId end
  end
  if #st.companies > 0 then return st.companies[1].id end
  return nil
end

local REL_COLORS = {
  {224,138, 46},   -- 1 持股
  { 47,111,176},   -- 2 交易
  {139, 92,246},   -- 3 借贷
  { 31,138, 72},   -- 4 同行业
}
local REL_NAMES = { '中心', '持股', '交易', '借贷', '同行业' }

-- 构建以 centerId 为中心的关系图数据：节点 + 连线
-- 关系类型按公司 owner / industry 派生（模内模拟，不依赖不存在的"关系查询"API）
local function buildNetwork(centerId)
  local st = getStore()
  local nodes, links = {}, {}
  local centerIdx, centerCo = findCompany(centerId)
  if not centerCo then return nodes, links, nil end

  local n = #st.companies
  -- 轻量级径向布局：节点均匀分布在球面上（黄金角螺旋）
  local golden = math.pi * (3 - math.sqrt(5))
  local placed = 0
  for i, co in ipairs(st.companies) do
    if co.status == 'active' then
      placed = placed + 1
      local isCenter = (co.id == centerId)
      local t, phi, r
      if isCenter then
        t, phi, r = 0, 0, 0
      else
        t = placed / math.max(n, 1)
        phi = golden * placed
        r = 1
      end
      -- 球面坐标转笛卡尔
      local cosT = math.cos(math.acos(1 - 2 * t))
      local sinT = math.sqrt(math.max(0, 1 - cosT * cosT))
      local nx = r * sinT * math.cos(phi)
      local ny = r * cosT
      local nz = r * sinT * math.sin(phi)
      local rev = num(co.finance.revenue)
      local size = 8 + clamp(math.floor(rev / 40000), 0, 14)  -- 体量→节点半径
      nodes[#nodes + 1] = {
        id = co.id, name = companyDisplayName(co), industry = co.industry,
        x = nx, y = ny, z = nz, size = size,
        group = isCenter and 1 or (1 + ((i * 3) % 4) + 1),  -- 1=中心, 2..5=关系类型
        isCenter = isCenter,
      }
    end
  end

  -- 连线：每个非中心节点连到中心；部分节点之间按行业相同再连一条
  local centerNodeIndex = 0
  for k, nd in ipairs(nodes) do if nd.isCenter then centerNodeIndex = k end end
  for k, nd in ipairs(nodes) do
    if not nd.isCenter and centerNodeIndex > 0 then
      links[#links + 1] = { a=centerNodeIndex, b=k, group=nd.group }
    end
  end
  -- 同行业相互连接（轻量关系网）
  for a = 1, #nodes do
    for b = a + 1, #nodes do
      if nodes[a].industry == nodes[b].industry and not nodes[a].isCenter and not nodes[b].isCenter then
        links[#links + 1] = { a=a, b=b, group=4 }
      end
    end
  end
  return nodes, links, centerCo
end

-- 3D 旋转投影：把球面节点投到 2D，返回按 z 排序的投影点
local function projectNetwork(nodes, rotX, rotY, ox, oy, radius)
  local projected = {}
  for _, nd in ipairs(nodes) do
    -- 绕 Y 轴
    local x1 = nd.x * math.cos(rotY) - nd.z * math.sin(rotY)
    local z1 = nd.x * math.sin(rotY) + nd.z * math.cos(rotY)
    -- 绕 X 轴
    local y1 = nd.y * math.cos(rotX) - z1 * math.sin(rotX)
    local z2 = nd.y * math.sin(rotX) + z1 * math.cos(rotX)
    projected[#projected + 1] = {
      sx = ox + x1 * radius,
      sy = oy + y1 * radius,
      depth = z2,
      node = nd,
    }
  end
  table.sort(projected, function(a, b) return a.depth < b.depth end)
  return projected
end

local function drawNetwork(rx, ry, rw, rh, nodes, links, rotX, rotY, zoomIdx)
  Drawing.setClipping(rx, ry, rw, rh)
  Drawing.setColor(255, 255, 255)
  Drawing.drawRect(rx, ry, rw, rh)
  local ox, oy = rx + rw / 2, ry + rh / 2
  local radius = math.min(rw, rh) * 0.36 * ZOOM_LEVELS[zoomIdx or 1]
  local proj = projectNetwork(nodes, rotX, rotY, ox, oy, radius)

  -- 连线（按深度调灰度）
  for _, ln in ipairs(links) do
    local pa, pb = proj[ln.a], proj[ln.b]
    if pa and pb then
      local depth = (pa.depth + pb.depth) / 2
      local shade = math.floor(150 + 60 * (depth + 1) / 2)
      Drawing.setColor(shade, shade + 4, shade + 10)
      Drawing.drawLine(pa.sx, pa.sy, pb.sx, pb.sy, 1)
    end
  end

  -- 节点（近大远小）
  for _, p in ipairs(proj) do
    local nd = p.node
    local rad = nd.size * (1 + 0.12 * p.depth)
    local col = nd.isCenter and {224,138,46} or REL_COLORS[(nd.group - 1) % #REL_COLORS + 1]
    Drawing.setColor(255, 255, 255)
    Drawing.drawCircle(p.sx - rad - 1, p.sy - rad - 1, rad*2 + 2, rad*2 + 2, 1)  -- 白色描边
    Drawing.setColor(col[1], col[2], col[3])
    Drawing.drawCircle(p.sx - rad, p.sy - rad, rad * 2, rad * 2, 1)                -- 实心圆节点
    Drawing.setColor(35, 48, 61)
    Drawing.drawText(nd.name, p.sx - #nd.name * 3, p.sy + rad + 4)
  end
  Drawing.resetClipping()
  Drawing.reset()
  return proj
end

openNetworkPage = function(centerId)
  if networkDialog and networkDialog.content and networkDialog.content:isValid() then return end
  local nodes, links, centerCo = buildNetwork(centerId)
  if not centerCo then Debug.toast('请先选择一家公司'); return end

  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='公司关系网络', width=772, height=510,
    closeable=true, pause=false, onClose=function() networkDialog=nil end,
  }
  networkDialog = dlg
  local c = dlg.content

  -- 标题 Label：HTML (140,56,320,32) -> (14,12,320,32)
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text='公司关系网络' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 副标题：HTML (140,92,420,22) -> (14,48,420,22)
  c:addLabel{ x=14, y=48, width=420, height=22,
              text='中心：'..companyDisplayName(centerCo)..' · '..#nodes..' 家关联公司 · 拖动旋转 / 双按钮缩放' }

  -- 旋转/缩放状态（闭包内共享）；第 -5 条：网络可缩放
  local rotX, rotY = -0.2, 0.4
  local netZoom = 1
  local netCanvas

  -- 关系网络 Canvas：HTML (140,124,560,354) -> (14,80,560,354)
  netCanvas = c:addCanvas{
    x=14, y=80, width=560, height=354,
    onDraw = function(self, rx, ry, rw, rh)
      drawNetwork(rx, ry, rw, rh, nodes, links, rotX, rotY, netZoom)
    end,
    onUpdate = function(self)
      -- 每帧轮询触点：用 speedX/speedY 更新旋转角
      local x, y, firstX, firstY, speedX, speedY = self:getTouchPoint()
      if x ~= nil then
        rotY = rotY + num(speedX) * 0.01
        rotX = clamp(rotX + num(speedY) * 0.01, -1.2, 1.2)
      end
    end,
    onClick = function(self)
      -- 点击节点：投影后找最近的节点打开详情
      local x, y = self:getTouchPoint()
      if not x then return end
      local ax, ay = self:getAbsoluteX(), self:getAbsoluteY()
      local proj = projectNetwork(nodes, rotX, rotY,
                     ax + 560/2, ay + 354/2, math.min(560,354)*0.36*ZOOM_LEVELS[netZoom])
      local best, bestD = nil, 900
      for _, p in ipairs(proj) do
        local d = (p.sx - x)^2 + (p.sy - y)^2
        if d < bestD then best, bestD = p, d end
      end
      if best and best.node and best.node.id then
        local targetId = best.node.id
        dlg.close()
        openCompanyDetail(targetId)
      end
    end,
  }

  -- 图例 Panel：HTML (712,124,172,354) -> (586,80,172,354)
  c:addLabel{ x=586, y=84, width=172, height=22, text='关系图例' }
  for j = 1, 5 do
    local ly = 112 + (j - 1) * 30
    local col = (j == 1) and {224,138,46} or REL_COLORS[(j - 1) % #REL_COLORS + 1]
    c:addCanvas{
      x=590, y=ly+4, width=12, height=12,
      onDraw = function(self, rx, ry, rw, rh)
        Drawing.setColor(col[1], col[2], col[3]); Drawing.drawRect(rx, ry, rw, rh)
        Drawing.reset()
      end,
    }
    c:addLabel{ x=608, y=ly, width=140, height=20, text=REL_NAMES[j] }
  end
  c:addLabel{ x=586, y=280, width=172, height=60,
              text='节点大小＝公司体量\n颜色＝关系类型\n中心为当前公司' }

  -- 缩放控制（第 -5 条）：－ / ＋ / 倍率
  local netZoomLbl = c:addLabel{ x=150, y=452, width=80, height=30,
                                 text='×' .. ZOOM_LEVELS[netZoom] }
  c:addButton{ x=14, y=446, width=44, height=40, text='－',
    onClick=function() netZoom=zoomClamp(netZoom-1); netZoomLbl:setText('×'..ZOOM_LEVELS[netZoom]) end }
  c:addButton{ x=62, y=446, width=44, height=40, text='＋',
    onClick=function() netZoom=zoomClamp(netZoom+1); netZoomLbl:setText('×'..ZOOM_LEVELS[netZoom]) end }

  -- 重置视角 Button：同时重置旋转与缩放
  c:addButton{
    x=236, y=446, width=140, height=40, text='↺ 重置视角',
    onClick = function() rotX, rotY = -0.2, 0.4; netZoom=1; netZoomLbl:setText('×'..ZOOM_LEVELS[netZoom]) end,
  }

  -- 返回 Button：HTML (764,490,120,40) -> (638,446,120,40)
  c:addButton{
    x=638, y=446, width=120, height=40, text='返回',
    onClick = function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3f. 证券市场：列表页 / 个股详情页 / 交易设置
--     对话框 772 x 510；坐标相对 dialog.content（= HTML 坐标 - 126,44）
--     涨跌配色遵循中国习惯：涨红跌绿
--------------------------------------------------------------------------------

local marketDialog  = nil
local stockDialog   = nil
local settingsDialog = nil
local selectedStockId = nil

-- 前向声明
local openStockDetail
local openMarketSettings

local function listedCompanies()
  local st = getStore()
  local out = {}
  for _, co in ipairs(st.companies) do
    if co.listed then out[#out + 1] = co end
  end
  return out
end

-- 证券列表页
local function openMarketList()
  if marketDialog and marketDialog.content and marketDialog.content:isValid() then return end
  ensureSecurities()
  local st = getStore()

  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='证券市场', width=772, height=510,
    closeable=true, pause=false, onClose=function() marketDialog=nil end,
  }
  marketDialog = dlg
  local c = dlg.content

  -- 标题：HTML (140,56) -> (14,12)
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text='证券市场' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 副标题：HTML (140,92) -> (14,48)
  c:addLabel{ x=14, y=48, width=500, height=22,
              text='交易中 · 涨跌幅限制 ±' .. st.market.limitUp .. '% · 最大杠杆 ' .. st.market.maxLeverage .. '×' }

  -- 证券列表 ListBox：HTML (140,124,744,326) -> (14,80,744,326)
  local list = c:addListBox{ x=14, y=80, width=744, height=326 }
  local rowRefs = {}
  local rebuildRows
  rebuildRows = function()
    for _, r in ipairs(rowRefs) do r:delete() end
    rowRefs = {}
    local listed = listedCompanies()
    for _, co in ipairs(listed) do
      local up = num(co.changePct) >= 0
      local pColor = up and UP_COLOR or DOWN_COLOR
      local sign = up and '▲ +' or '▼ '
      local row = list:addCanvas{
        height=44,
        onDraw = function(self, rx, ry, rw, rh)
          if co.id == selectedStockId then
            Drawing.setColor(232, 241, 255)
          else
            Drawing.setColor(255, 255, 255)
          end
          Drawing.drawRect(rx, ry, rw, rh)
          Drawing.setColor(238, 241, 244)
          Drawing.drawRect(rx, ry + rh - 1, rw, 1)
          Drawing.reset()
        end,
        onClick = function() selectedStockId = co.id end,
      }
      rowRefs[#rowRefs + 1] = row
      -- 代码
      local codeLbl = row:addLabel{ x=10, y=13, width=70, height=20, text=co.id }
      if Font and Font.SMALL then codeLbl:setFont(Font.SMALL) end
      -- 名称（破产加后缀）
      row:addLabel{ x=82, y=11, width=110, height=22, text=companyDisplayName(co) }
      -- 估值
      row:addLabel{ x=300, y=11, width=120, height=22,
                    text='估 ¤ ' .. TheoTown.formatNumber(num(co.valuation), false, true) }
      -- 股价
      row:addLabel{ x=430, y=11, width=100, height=22,
                    text='¤ ' .. string.format('%.2f', num(co.price)) }
      -- 涨跌幅（Canvas 自绘，涨红跌绿）
      row:addCanvas{
        x=560, y=13, width=100, height=20,
        onDraw = function(self, rx, ry, rw, rh)
          Drawing.setColor(pColor[1], pColor[2], pColor[3])
          Drawing.drawText(sign .. string.format('%.2f%%', num(co.changePct)), rx, ry)
          Drawing.reset()
        end,
      }
      -- 走势线
      row:addCanvas{
        x=660, y=9, width=74, height=24,
        onDraw = function(self, rx, ry, rw, rh)
          drawSparkline(self, rx, ry, rw, rh, co.closes, pColor)
        end,
      }
      -- 详情箭头
      row:addButton{
        x=720, y=10, width=22, height=24, text='›',
        onClick = function()
          selectedStockId = co.id
          dlg.close()
          openStockDetail(co.id)
        end,
      }
    end
  end
  rebuildRows()

  -- 设置按钮：HTML (140,462,140,40) -> (14,418,140,40)
  c:addButton{
    x=14, y=418, width=140, height=40, text='⚙ 交易设置',
    onClick = function() openMarketSettings() end,
  }
  -- 返回按钮：HTML (764,462,120,40) -> (638,418,120,40)
  c:addButton{
    x=638, y=418, width=120, height=40, text='返回',
    onClick = function() dlg.close() end,
  }
end

-- 交易设置对话框
openMarketSettings = function()
  if settingsDialog and settingsDialog.content and settingsDialog.content:isValid() then return end
  local st = getStore()
  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='交易设置', width=772, height=510,
    closeable=true, pause=false, onClose=function() settingsDialog=nil end,
  }
  settingsDialog = dlg
  local c = dlg.content

  -- 标题
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text='交易设置' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 设置项 Panel：HTML (140,112,560,300) -> (14,68,560,300)
  c:addLabel{ x=14, y=68, width=160, height=24, text='开盘时间' }
  local tfOpen = c:addTextField{ x=180, y=64, width=180, height=26, text=st.market.openTime }
  c:addLabel{ x=14, y=108, width=160, height=24, text='收盘时间' }
  local tfClose = c:addTextField{ x=180, y=104, width=180, height=26, text=st.market.closeTime }
  c:addLabel{ x=14, y=148, width=160, height=24, text='涨停幅度 (%)' }
  local tfUp = c:addTextField{ x=180, y=144, width=180, height=26, text=tostring(st.market.limitUp) }
  c:addLabel{ x=14, y=188, width=160, height=24, text='跌停幅度 (%)' }
  local tfDown = c:addTextField{ x=180, y=184, width=180, height=26, text=tostring(st.market.limitDown) }
  c:addLabel{ x=14, y=228, width=160, height=24, text='最大杠杆倍率' }
  local tfLev = c:addTextField{ x=180, y=224, width=180, height=26, text=tostring(st.market.maxLeverage) }

  -- 保存：HTML (140,440,140,40) -> (14,396,140,40)
  c:addButton{
    x=14, y=396, width=140, height=40, text='保存',
    onClick = function()
      local ot = tfOpen:getText(); if ot and ot ~= '' then st.market.openTime = ot end
      local ct = tfClose:getText(); if ct and ct ~= '' then st.market.closeTime = ct end
      local u = tonumber(tfUp:getText()); if u then st.market.limitUp = clamp(u, 1, 100) end
      local d = tonumber(tfDown:getText()); if d then st.market.limitDown = clamp(d, 1, 100) end
      local lv = tonumber(tfLev:getText()); if lv then st.market.maxLeverage = clamp(math.floor(lv), 1, 20) end
      Debug.toast('交易设置已保存')
      dlg.close()
    end,
  }
  -- 返回：HTML (560,440,140,40) -> (434,396,140,40)
  c:addButton{
    x=434, y=396, width=140, height=40, text='返回',
    onClick = function() dlg.close() end,
  }
end

-- 个股详情页
openStockDetail = function(id)
  if stockDialog and stockDialog.content and stockDialog.content:isValid() then return end
  local _, co = findCompany(id)
  if not co then Debug.toast('股票不存在'); return end
  ensureSecurities()
  local st = getStore()

  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='个股详情', width=772, height=510,
    closeable=true, pause=false, onClose=function() stockDialog=nil end,
  }
  stockDialog = dlg
  local c = dlg.content

  -- 股票名 Title（破产加后缀）：HTML (140,54) -> (14,10)
  local title = c:addLabel{ x=14, y=10, width=320, height=30, text=companyDisplayName(co) }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 价格/涨跌副标题：HTML (140,88) -> (14,44)
  local chg = num(co.changePct)
  local up = chg >= 0
  c:addLabel{ x=14, y=44, width=524, height=24,
              text=string.format('¤ %.2f　%s%.2f%%　估值 ¤ %s　开盘 ¤ %.2f',
                    num(co.price), up and '▲ +' or '▼ ', chg,
                    TheoTown.formatNumber(num(co.valuation), false, true), num(co.openPrice)) }
  -- K 线缩放按钮（第 -5 条）
  local kZoomLbl = c:addLabel{ x=668, y=44, width=90, height=24,
                               text='×' .. ZOOM_LEVELS[kZoom] }
  c:addButton{ x=540, y=44, width=34, height=24, text='－',
               onClick=function() kZoom=zoomClamp(kZoom-1); kZoomLbl:setText('×'..ZOOM_LEVELS[kZoom]) end }
  c:addButton{ x=578, y=44, width=34, height=24, text='＋',
               onClick=function() kZoom=zoomClamp(kZoom+1); kZoomLbl:setText('×'..ZOOM_LEVELS[kZoom]) end }
  c:addButton{ x=616, y=44, width=46, height=24, text='重置',
               onClick=function() kZoom=1; kZoomLbl:setText('×'..ZOOM_LEVELS[kZoom]) end }

  -- K 线缩放档位（第 -5 条）
  local kZoom = 1

  -- K线 Canvas：HTML (140,118,744,238) -> (14,74,744,238)
  c:addCanvas{
    x=14, y=74, width=744, height=238,
    onDraw = function(self, rx, ry, rw, rh)
      drawCandlestick(rx, ry, rw, rh, zoomWindow(companyBars(co), kZoom))
    end,
  }

  -- 交易 Panel：HTML (140,368,390,136) -> (14,324,390,136)
  local qty = 100
  local leverage = 1
  c:addLabel{ x=14, y=326, width=200, height=24,
              text='¤ ' .. string.format('%.2f', num(co.price)) .. ' / 股' }
  -- 买入/抛售
  c:addButton{
    x=14, y=356, width=90, height=30, text='买入',
    onClick = function()
      local port = st.portfolio[co.id] or { shares=0, avgPrice=0, leverage=1 }
      local cost = num(co.price) * qty * leverage
      -- 模内模拟：仅记录持仓，不触碰游戏金钱
      local newShares = port.shares + qty
      port.avgPrice = (port.avgPrice * port.shares + num(co.price) * qty) / math.max(newShares, 1)
      port.shares = newShares
      port.leverage = leverage
      st.portfolio[co.id] = port
      Debug.toast('模拟买入 ' .. qty .. ' 股（' .. leverage .. '× 杠杆）')
    end,
  }
  c:addButton{
    x=110, y=356, width=90, height=30, text='抛售',
    onClick = function()
      local port = st.portfolio[co.id]
      if not port or port.shares <= 0 then Debug.toast('无持仓'); return end
      port.shares = math.max(0, port.shares - qty)
      st.portfolio[co.id] = port
      Debug.toast('模拟抛售 ' .. qty .. ' 股')
    end,
  }
  -- 杠杆 Slider（getValue/setValue 回调模式）
  c:addLabel{ x=210, y=356, width=48, height=24, text='杠杆' }
  c:addSlider{
    x=258, y=356, width=130, height=24,
    minValue=1, maxValue=math.max(1, st.market.maxLeverage),
    getValue = function() return leverage end,
    setValue = function(v) leverage = clamp(math.floor(v + 0.5), 1, st.market.maxLeverage) end,
    getText = function(v) return math.floor(v + 0.5) .. '×' end,
  }
  -- 数量输入
  c:addLabel{ x=14, y=398, width=48, height=24, text='数量' }
  local tfQty = c:addTextField{ x=62, y=394, width=110, height=26, text=tostring(qty) }
  c:addButton{
    x=180, y=394, width=80, height=26, text='设定',
    onClick = function()
      local q = tonumber(tfQty:getText())
      if q then qty = clamp(math.floor(q), 1, 100000) end
    end,
  }
  -- 持仓显示
  local port = st.portfolio[co.id] or { shares=0, avgPrice=0 }
  c:addLabel{ x=276, y=398, width=130, height=24,
              text='持仓 ' .. port.shares .. ' 股' }

  -- 股民言论 ListBox：HTML (542,368,342,136) -> (416,324,342,136)
  local chat = c:addListBox{ x=416, y=324, width=342, height=136 }
  local msgs = st.chatter[co.id] or {}
  for _, m in ipairs(msgs) do
    local row = chat:addCanvas{ height=26 }
    row:addLabel{ x=8, y=4, width=330, height=20, text='股民：' .. m }
  end

  -- 返回：HTML (764,476,120,32) -> (638,432,120,32)
  c:addButton{
    x=638, y=432, width=120, height=32, text='返回',
    onClick = function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3g. 需求系统：四类货物 + 多段进度条
--     对话框 772 x 510；坐标相对 dialog.content（= HTML 坐标 - 126,44）
--------------------------------------------------------------------------------

local demandDialog = nil
local demandCatIndex = 1

-- 货物类别定义（顺序 = 标签栏顺序）
local GOODS_CATEGORIES = {
  { name='食物', en='Food',     goods={'肉类','鱼类','蛋类','奶类','稻米','面粉','酒类'} },
  { name='服饰', en='Clothes',  goods={'衣装','奢侈品'} },
  { name='娱乐', en='Leisure',  goods={'娱乐服务'} },
  { name='生产', en='Goods',    goods={'电子元器件','软件','金属','石材','木材','棉花'} },
}

-- 需求数据初始化：基于城市人口规模推导各货物需求/持有/自产/进口
-- 每个货物 {need, hold, pro, imp}；只读官方数据 + 模内模拟
local function ensureDemand()
  local st = getStore()
  local pop =
      num(City.getPeople(0)) + num(City.getPeople(1)) + num(City.getPeople(2))
  local jobs =
      num(City.getCommercialJobs(0)) + num(City.getCommercialJobs(1)) + num(City.getCommercialJobs(2))
    + num(City.getIndustrialJobs(0)) + num(City.getIndustrialJobs(1)) + num(City.getIndustrialJobs(2))
  local scale = clamp(pop / 1000, 0.2, 20)

  for ci, cat in ipairs(GOODS_CATEGORIES) do
    st.demand[ci] = st.demand[ci] or {}
    for gi, gname in ipairs(cat.goods) do
      local key = tostring(ci) .. '_' .. tostring(gi)
      if not st.demand[ci][key] then
        local seed = ci * 100 + gi
        local need = (40 + City.noise(seed, 17) * 60) * scale
        local selfRate = clamp(0.2 + jobs / math.max(pop, 1) * 0.3 + City.noise(seed, 31) * 0.4, 0, 0.95)
        local hold = need * (0.3 + City.noise(seed, 23) * 0.6)
        local pro  = need * selfRate
        local imp  = math.max(0, need - pro)
        st.demand[ci][key] = { name=gname, need=need, hold=hold, pro=pro, imp=imp }
      end
    end
  end
end

-- 需求满足度 / 人口影响（供副标题与第 8 块 tick 使用）
local function demandSummary()
  local st = getStore()
  local totalNeed, totalGap = 0, 0
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    for gi = 1, #cat.goods do
      local d = st.demand[ci][tostring(ci) .. '_' .. tostring(gi)]
      if d then
        totalNeed = totalNeed + num(d.need)
        totalGap = totalGap + math.max(0, num(d.need) - num(d.hold))
      end
    end
  end
  local satisfy = clamp(1 - totalGap / math.max(totalNeed, 1), 0, 1)
  return satisfy, totalGap
end

local function openDemandPage()
  if demandDialog and demandDialog.content and demandDialog.content:isValid() then return end
  ensureDemand()
  local st = getStore()

  local dlg = createDraggableWindow{
    icon=Icon.SETTINGS, title='需求系统', width=772, height=510,
    closeable=true, pause=false, onClose=function() demandDialog=nil end,
  }
  demandDialog = dlg
  local c = dlg.content

  -- 标题：HTML (140,56) -> (14,12)
  local title = c:addLabel{ x=14, y=12, width=320, height=32, text='需求系统' }
  if Font and Font.BIG then title:setFont(Font.BIG) end

  -- 副标题：HTML (140,92) -> (14,48)
  local sub = c:addLabel{ x=14, y=48, width=560, height=22 }
  local function refreshSub()
    local s = demandSummary()
    sub:setText(string.format('需求满足度 %.0f%% · 缺口货物由进口补足 · 影响人口增减', s * 100))
  end
  refreshSub()

  -- 前向声明：货物列表重建（供类别切换与开关回调引用）
  local rebuildGoods
  -- 进度条缩放档位（第 -5 条）
  local demandZoom = 1

  -- 类别标签栏：HTML (140,122,744,36) -> (14,78,744,36)
  local catBtns = {}
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    local b = c:addButton{
      x=14 + (ci - 1) * 96, y=78, width=90, height=36, text=cat.name,
      isPressed = function() return demandCatIndex == ci end,
      onClick = function()
        demandCatIndex = ci
        refreshSub()
        rebuildGoods()
      end,
    }
    catBtns[ci] = b
  end

  -- 货物需求 ListBox：HTML (140,166,560,300) -> (14,122,560,300)
  local list = c:addListBox{ x=14, y=122, width=560, height=300 }
  local rowRefs = {}
  rebuildGoods = function()
    for _, r in ipairs(rowRefs) do r:delete() end
    rowRefs = {}
    local ci = demandCatIndex
    local cat = GOODS_CATEGORIES[ci]
    for gi, gname in ipairs(cat.goods) do
      local d = st.demand[ci][tostring(ci) .. '_' .. tostring(gi)]
      if d then
        local row = list:addCanvas{ height=50 }
        rowRefs[#rowRefs + 1] = row
        -- 货物名 + 类别
        row:addLabel{ x=10, y=4, width=110, height=20, text=d.name }
        local en = row:addLabel{ x=10, y=24, width=110, height=14, text=cat.en }
        if Font and Font.SMALL then en:setFont(Font.SMALL) end
        -- 多段进度条 Canvas
        row:addCanvas{
          x=124, y=12, width=330, height=26,
          onDraw = function(self, rx, ry, rw, rh)
            drawDemandBar(rx, ry, rw, rh, d, st.demandShow, demandZoom)
          end,
        }
        -- 数值
        row:addLabel{ x=468, y=14, width=100, height=22,
                      text='持' .. math.floor(num(d.hold)) .. ' 需' .. math.floor(num(d.need)) }
      end
    end
  end

  -- 图例/开关 Panel：HTML (712,166,172,300) -> (586,122,172,300)
  c:addLabel{ x=586, y=126, width=172, height=22, text='分段显示' }
  local segDefs = {
    {key='hold', name='持有', color=SEG_COLORS.hold},
    {key='pro',  name='自产', color=SEG_COLORS.pro},
    {key='imp',  name='进口', color=SEG_COLORS.imp},
    {key='need', name='需求', color=SEG_COLORS.need},
  }
  local swBtns = {}
  for j, sd in ipairs(segDefs) do
    local ly = 156 + (j - 1) * 44
    -- 色块 Canvas
    c:addCanvas{
      x=586, y=ly+6, width=12, height=12,
      onDraw = function(self, rx, ry, rw, rh)
        Drawing.setColor(sd.color[1], sd.color[2], sd.color[3])
        Drawing.drawRect(rx, ry, rw, rh)
        Drawing.reset()
      end,
    }
    c:addLabel{ x=602, y=ly, width=60, height=24, text=sd.name }
    -- 开关按钮（toggle）
    local b = c:addButton{
      x=660, y=ly+2, width=64, height=22,
      text = st.demandShow[sd.key] and '显示' or '隐藏',
      isPressed = function() return st.demandShow[sd.key] end,
      onClick = function(self)
        st.demandShow[sd.key] = not st.demandShow[sd.key]
        self:setText(st.demandShow[sd.key] and '显示' or '隐藏')
        rebuildGoods()
      end,
    }
    swBtns[sd.key] = b
  end
  c:addLabel{ x=586, y=352, width=172, height=60,
              text='需求缺口影响人口增减；\n公司开设追随需求变化，\n并反馈到市场与股价。' }

  rebuildGoods()

  -- 进度条缩放控制（第 -5 条）
  local dZoomLbl = c:addLabel{ x=430, y=446, width=100, height=32,
                               text='条缩放 ×' .. ZOOM_LEVELS[demandZoom] }
  local function applyDZoom(delta)
    demandZoom = zoomClamp(demandZoom + delta)
    dZoomLbl:setText('条缩放 ×' .. ZOOM_LEVELS[demandZoom])
  end
  c:addButton{ x=356, y=444, width=32, height=34, text='－',
               onClick=function() applyDZoom(-1) end }
  c:addButton{ x=392, y=444, width=32, height=34, text='＋',
               onClick=function() applyDZoom(1) end }

  -- 返回：HTML (764,482,120,40) -> (638,438,120,40)
  c:addButton{
    x=638, y=438, width=120, height=40, text='返回',
    onClick = function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3h. 月度决策：公司 / 证券 / 需求（第 8 块，直接写 Lua，无预览页）
--     所有决策只在 getStore() 内部模拟；绝不修改游戏金钱、人口、经济上限。
--------------------------------------------------------------------------------

-- 向序列追加并限制长度（FIFO）
local function pushCapped(arr, v, cap)
  arr[#arr + 1] = v
  while #arr > cap do table.remove(arr, 1) end
end

-- 行业 → 需求类别映射（用于把货物供需景气传导到公司经营与股价）
local INDUSTRY_DEMAND_MAP = {
  ['科技']='生产', ['制造']='生产', ['建筑']='生产', ['金融']='生产', ['能源']='生产',
  ['农业']='食物', ['物流']='食物', ['商业']='服饰', ['服务']='娱乐', ['文化']='娱乐',
}

-- 某类别的供需缺口率 0..1
local function categoryGapRate(st, catIndex)
  local cat = GOODS_CATEGORIES[catIndex]
  if not cat then return 0 end
  local need, gap = 0, 0
  for gi = 1, #cat.goods do
    local d = st.demand[catIndex][tostring(catIndex) .. '_' .. tostring(gi)]
    if d then
      need = need + num(d.need)
      gap = gap + math.max(0, num(d.need) - num(d.hold))
    end
  end
  return clamp(gap / math.max(need, 1), 0, 1)
end

-- 行业景气度 = 1 - 相关类别缺口率（越高越景气）
local function industryProsperity(st, industry)
  local want = INDUSTRY_DEMAND_MAP[industry]
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    if cat.name == want then return 1 - categoryGapRate(st, ci) end
  end
  local s = demandSummary()
  return s
end

-- 更新单家公司月度经营（只读需求数据 + 模内噪声）
local function updateCompanyFinance(st, co, month)
  local f = co.finance
  local prosperity = industryProsperity(st, co.industry)
  local n = City.noise((co.seed or 1) + month * 0.37, 57)
  local revTrend = (prosperity - 0.8) * 0.12 + (n - 0.5) * 0.06
  f.revenue = math.max(1000, math.floor(f.revenue * (1 + revTrend)))
  local profit = clamp(num(f.profit) + (prosperity - 0.8) * 6
                       + (City.noise(month, co.seed or 1) - 0.5) * 5, -30, 40)
  f.profit = math.floor(profit * 10) / 10
  f.cost   = math.floor(f.revenue * (1 - f.profit / 100))
  f.equity = f.equity + f.revenue * f.profit / 100          -- 净利润累积
  f.debt   = math.floor(f.debt * 1.01)                     -- 债务月息 1%
  co.history = co.history or {}
  co.history.profit = co.history.profit or {}
  pushCapped(co.history.profit, f.profit, 24)
end

-- 单公司决策：破产 / 上市 / 贷款 / 融资（返回决策名或 nil）
local function companyDecision(st, co)
  if co.status ~= 'active' then return nil end
  local f = co.finance
  local rev = f.revenue

  -- 破产：资不抵债
  if f.equity < 0 or (f.debt > f.equity * 3 and f.profit < 0) then
    co.status = 'bankrupt'
    logEvent(st, string.format('%s 资不抵债，宣告破产', co.name))
    return '破产'
  end

  -- 上市：未上市且规模达标
  if not co.listed and f.equity > rev * 2.5 and rev > 150000 then
    co.listed = true
    co.price = math.floor((30 + City.noise(co.seed or 1, 61) * 120) * 100) / 100
    co.shares = co.shares or 1000
    co.closes = {}
    for k = 1, 40 do co.closes[k] = co.price end
    co.openPrice = co.price
    co.valuation = math.floor(co.price * co.shares * 1.1)
    co.changePct = 0
    logEvent(st, string.format('%s 达到上市标准，正式挂牌', co.name))
    return '上市'
  end

  -- 贷款：亏损且负债率尚可时补充流动资金
  if f.profit < 0 and f.debt < f.equity * 2 then
    local loan = math.floor(rev * 0.3)
    f.debt = f.debt + loan
    f.equity = f.equity + loan * 0.8
    logEvent(st, string.format('%s 获流动资金贷款 %s', co.name, TheoTown.formatNumber(loan)))
    return '贷款'
  end

  -- 股权融资：盈利但权益偏低时增发（公众持股上升）
  if f.profit > 8 and f.equity < rev * 1.2 then
    local raise = math.floor(rev * 0.5)
    f.equity = f.equity + raise
    for _, sh in ipairs(co.shareholders) do
      if sh.name == '公众' then sh.pct = clamp(sh.pct + 5, 0, 80) end
      if sh.name == '创始人' then sh.pct = clamp(sh.pct - 5, 10, 100) end
    end
    logEvent(st, string.format('%s 完成股权融资 %s', co.name, TheoTown.formatNumber(raise)))
    return '融资'
  end
  return nil
end

-- 收购：强势公司收购体量小且亏损的活跃公司
local function acquisitionPass(st)
  for _, acq in ipairs(st.companies) do
    if acq.status == 'active' and acq.finance.equity > 500000 and acq.finance.profit > 10 then
      for _, target in ipairs(st.companies) do
        if target.status == 'active' and target.id ~= acq.id
           and target.finance.equity < acq.finance.equity * 0.15
           and target.finance.profit < 0 then
          target.status = 'acquired'
          target.acquirer = acq.id
          acq.finance.equity = acq.finance.equity + target.finance.equity * 0.5
          acq.relations[target.id] = 'acquired'
          logEvent(st, string.format('%s 收购了 %s', acq.name, target.name))
          break
        end
      end
    end
  end
end

-- 证券市场月度更新：价格随盈利与景气波动，应用涨跌停，滚动收盘价
local function updateSecurities(st, month)
  local up   = num(st.market.limitUp);   if up <= 0 then up = 10 end
  local down = num(st.market.limitDown); if down <= 0 then down = 10 end
  for _, co in ipairs(st.companies) do
    if co.listed and co.status == 'active' then
      local prosperity = industryProsperity(st, co.industry)
      local n = City.noise((co.seed or 1) + month * 0.53, 71)
      local pct = num(co.finance.profit) * 0.35 + (prosperity - 0.8) * 20 + (n - 0.5) * 6
      pct = clamp(pct, -down, up)                             -- 涨跌停限制
      local prev = co.price
      local newPrice = math.floor(math.max(1, prev * (1 + pct / 100)) * 100) / 100
      co.openPrice = prev
      co.price = newPrice
      co.changePct = pct
      co.valuation = math.floor(newPrice * num(co.shares) * 1.1)
      co.closes = co.closes or {}
      pushCapped(co.closes, newPrice, 40)
      local pos = st.portfolio[co.id]
      if pos then pos.lastPrice = newPrice end                -- 仅更新模内持仓市值
      local ch = st.chatter[co.id] or {}
      local msg = (pct > 2) and '放量上涨，追一波！'
               or (pct < -2) and '跌破支撑，赶紧跑'
               or '横盘震荡，继续观望'
      table.insert(ch, msg)
      while #ch > 12 do table.remove(ch, 1) end
      st.chatter[co.id] = ch
    elseif co.status ~= 'active' and co.listed then
      co.changePct = -down
    end
  end
  -- 杠杆约束：不超过设置的最大杠杆倍率
  local maxLev = num(st.market.maxLeverage)
  if maxLev > 0 then
    for _, pos in pairs(st.portfolio) do
      if num(pos.leverage) > maxLev then pos.leverage = maxLev end
    end
  end
end

-- 需求月度演化：缺口驱动模内人口趋势；旺盛行业催生新公司
local function demandTick(st, month)
  local satisfy = demandSummary()
  st.demand = st.demand or {}
  local prev = num(st.demand.popTrend)
  if prev <= 0 then prev = 100 end
  st.demand.popTrend = math.floor((prev + (satisfy - 0.85) * 6) * 10) / 10
  st.demand.lastSatisfy = math.floor(satisfy * 1000) / 10

  -- 缺口最大的类别最可能开设新公司
  local worstCi, worstGap = 0, 0
  for ci = 1, #GOODS_CATEGORIES do
    local g = categoryGapRate(st, ci)
    if g > worstGap then worstGap = g; worstCi = ci end
  end
  local openSeed = City.noise(month * 0.91, 97)
  -- 公司诞生三条件（人口>0 / 市场需求>0 / 就业需求>0）缺一不可；
  -- 且必须有一栋空闲建筑可绑定（一家公司绑定一栋建筑）。
  if worstCi > 0 and worstGap > 0.25 and satisfy > 0.4 and openSeed > 0.66
     and #st.companies < 24 and canCreateCompany(st) then
    local b = pickFreeBuilding(st)
    if b then
      local co = makeCompany(st, st.companySeq + 1 + month, b)
      st.companies[#st.companies + 1] = co
      ensureSecurities()   -- 让新公司补齐证券字段（如被判定上市）
      logEvent(st, string.format('%s 行业需求旺盛，%s 新设成立于 (%d,%d)',
        GOODS_CATEGORIES[worstCi].name, co.name, b.x, b.y))
    end
  end
end

-- 月度总调度
local function monthlyTick()
  local st = getStore()
  st.month = (st.month or 0) + 1
  local satisfy = demandSummary()
  syncCompaniesWithZones()   -- 建议-1：商业/办公区扩张 → 新设公司
  for _, co in ipairs(st.companies) do
    updateCompanyFinance(st, co, st.month)
    companyDecision(st, co)
  end
  acquisitionPass(st)
  updateSecurities(st, st.month)
  demandTick(st, st.month)
  logEvent(st, string.format('第 %d 月结算完成 · 需求满足度 %.0f%%', st.month, satisfy * 100))
end

-- 经济日志对话框：展示每月 tick 决策结果
local logDialog = nil
local function openEconomicLog()
  if logDialog and logDialog.content and logDialog.content:isValid() then return end
  local dlg = createDraggableWindow{
    icon = Icon.SETTINGS, title = '经济日志',
    width = 772, height = 510, closeable = true,
  }
  logDialog = dlg
  dlg.onClose = function() logDialog = nil end
  local c = dlg.content
  c:addLabel{ x=14, y=12, width=400, height=32, text='经济日志' }
  local st = getStore()
  c:addLabel{
    x=14, y=48, width=740, height=22,
    text=string.format('已运行 %d 个月 · 模内人口趋势 %.1f · 仅模内模拟，不影响游戏经济',
      st.month or 0, num(st.demand.popTrend)),
  }
  local list = c:addListBox{ x=14, y=78, width=744, height=388 }
  st.events = st.events or {}
  if #st.events == 0 then
    local row = list:addCanvas{ height=30 }
    row:addLabel{ x=8, y=6, width=660, height=20, text='尚无结算记录，度过一个月后自动生成' }
  end
  for _, ev in ipairs(st.events) do
    local row = list:addCanvas{ height=30 }
    row:addLabel{ x=8, y=6, width=64, height=20, text='第' .. tostring(ev.m) .. '月' }
    row:addLabel{ x=78, y=6, width=650, height=20, text=ev.text }
  end
  c:addButton{ x=638, y=474, width=120, height=32, text='返回',
    onClick=function() dlg.close() end }
end

--------------------------------------------------------------------------------
-- 3g. 界面设置：统一缩放滚动条 + 空白页面预览
--     说明：官方脚本 API 无法把选项注入游戏原生「设置」界面（无对应回调），
--     故本页作为模组的设置入口，从「经济」菜单进入。偏好存当前存档，
--     每个存档的窗口大小彼此独立。
--------------------------------------------------------------------------------

local uiSettingsDialog = nil
local previewDialog = nil

-- 前向声明：预览页「返回设置」按钮引用（避免闭包捕获 nil）
local openUiSettings

-- 打开一个按当前缩放渲染的空白示例窗口（直观确认尺寸）
local function openPreviewPage()
  if previewDialog and previewDialog.content and previewDialog.content:isValid() then
    return
  end
  local dlg = createDraggableWindow{
    title='页面尺寸预览', width=620, height=360,
    pause=false, onClose=function() previewDialog=nil end,
  }
  previewDialog = dlg
  local c = dlg.content
  local t = c:addLabel{ x=14, y=12, width=400, height=30, text='空白页面预览' }
  if Font and Font.BIG then t:setFont(Font.BIG) end
  c:addLabel{ x=14, y=48, width=560, height=20,
              text='这是按当前缩放比例渲染的空白页面，可拖动标题栏移动' }
  -- 示例内容：一块自绘画布 + 两行示例文本，体现信息密度
  c:addCanvas{
    x=14, y=76, width=560, height=180,
    onDraw = function(self, rx, ry, rw, rh)
      Drawing.setClipping(rx, ry, rw, rh)
      Drawing.setColor(247, 249, 251) Drawing.drawRect(rx, ry, rw, rh)
      Drawing.setColor(210, 216, 224) Drawing.drawRect(rx, ry, rw, 1)
      for i=1,3 do
        local ly = ry + 24 + (i-1)*52
        Drawing.setColor(226, 232, 238) Drawing.drawRect(rx+16, ly, rw-32, 40)
        Drawing.setColor(150, 160, 172)
        Drawing.drawText('示例内容 '..i, rx+28, ly+12)
      end
      Drawing.resetClipping(); Drawing.reset()
    end,
  }
  c:addButton{ x=14, y=268, width=120, height=34, text='返回设置',
    onClick=function() dlg.close(); openUiSettings() end }
  c:addButton{ x=638, y=268, width=120, height=34, text='关闭',
    onClick=function() dlg.close() end }
end

openUiSettings = function()
  if uiSettingsDialog and uiSettingsDialog.content and uiSettingsDialog.content:isValid() then
    return
  end
  local st = getStore()
  local dlg = createDraggableWindow{
    title='界面设置', width=620, height=360,
    pause=false, onClose=function() uiSettingsDialog=nil end,
  }
  uiSettingsDialog = dlg
  local c = dlg.content

  local t = c:addLabel{ x=14, y=12, width=400, height=30, text='界面设置' }
  if Font and Font.BIG then t:setFont(Font.BIG) end
  c:addLabel{ x=14, y=46, width=560, height=20,
              text='统一调整所有模组页面的大小（0.5× ~ 1.5×），偏好随本存档保存' }

  -- 当前缩放数值（实时刷新）
  local scaleLbl = c:addLabel{ x=14, y=84, width=200, height=28 }
  local function refreshLbl()
    scaleLbl:setText(string.format('页面缩放：%.0f%%', getUiScale() * 100))
  end
  refreshLbl()

  -- 滚动条：getValue/setValue 回调（官方 Slider 不自存数值）
  c:addSlider{
    x=14, y=118, width=560, height=30,
    minValue=UI_SCALE_MIN, maxValue=UI_SCALE_MAX,
    getValue=function() return getUiScale() end,
    setValue=function(v) setUiScale(v); refreshLbl() end,
    getText=function(v) return string.format('%.0f%%', v * 100) end,
  }

  c:addLabel{ x=14, y=158, width=560, height=40,
              text='提示：缩放改动在下次打开页面时生效；关闭并重新打开即可看到效果。' }

  -- 预览空白页面按钮
  c:addButton{ x=14, y=210, width=180, height=40, text='◫ 预览空白页面',
    onClick=function()
      dlg.close()
      openPreviewPage()
    end,
  }

  -- 恢复默认
  c:addButton{ x=206, y=210, width=140, height=40, text='↺ 恢复默认',
    onClick=function() setUiScale(1.0); refreshLbl() end,
  }

  -- 保存并返回
  c:addButton{ x=638, y=210, width=120, height=40, text='保存',
    onClick=function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 3z. 数据保存与导出
--   保存：所有业务数据都在 City.getStorage()[STORE_KEY]，随存档自动保存。
--   导出：Lua 无直接文件/剪贴板 API，采用双轨：
--     (a) TheoTown.registerCommand('econ_export') 在控制台输出完整 JSON（可复制）；
--     (b) 同步写入 TheoTown.getFileStorage() 全局导出槽（跨存档持久，作兜底）。
--------------------------------------------------------------------------------

local EXPORT_SLOT = 'ttEconLastExport'   -- 全局文件存储里的导出槽键

-- Lua 值 → JSON 字符串（支持 number/string/boolean/table/nil，含循环引用保护）
local function jsonEncode(v, seen, depth)
  depth = depth or 0
  if depth > 32 then return 'null' end
  local t = type(v)
  if t == 'nil' then return 'null' end
  if t == 'number' then
    if v ~= v or v == math.huge or v == -math.huge then return 'null' end
    return tostring(v)
  end
  if t == 'boolean' then return v and 'true' or 'false' end
  if t == 'string' then
    local s = v:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n'):gsub('\r', '\\r'):gsub('\t', '\\t')
    return '"' .. s .. '"'
  end
  if t == 'table' then
    seen = seen or {}
    if seen[v] then return 'null' end
    seen[v] = true
    -- 判定数组还是对象
    local isArray, maxIdx, cnt = true, 0, 0
    for k in pairs(v) do
      cnt = cnt + 1
      if type(k) ~= 'number' then isArray = false
      elseif k > maxIdx then maxIdx = k end
    end
    if isArray and cnt == maxIdx then
      local parts = {}
      for i = 1, maxIdx do parts[#parts + 1] = jsonEncode(v[i], seen, depth + 1) end
      seen[v] = nil
      return '[' .. table.concat(parts, ',') .. ']'
    else
      local parts = {}
      for k, val in pairs(v) do
        local key = (type(k) == 'number') and ('"' .. tostring(k) .. '"') or jsonEncode(tostring(k), seen, depth + 1)
        parts[#parts + 1] = key .. ':' .. jsonEncode(val, seen, depth + 1)
      end
      seen[v] = nil
      return '{' .. table.concat(parts, ',') .. '}'
    end
  end
  return 'null'
end

-- 生成完整导出 JSON（含存档名、城市信息、全部模组数据）
local function buildExportJson()
  local st = getStore()
  local city = {
    name     = City.getName and City.getName() or '',
    fileName = City.getFileName and City.getFileName() or '',
    year     = City.getYear and City.getYear() or 0,
    month    = City.getMonth and City.getMonth() or 0,
  }
  local payload = {
    format   = 'ttEconExport',
    version  = 1,
    exported = os.date and os.date('%Y-%m-%d %H:%M:%S') or '',
    city     = city,
    data     = st,
  }
  return jsonEncode(payload)
end

-- 执行导出：写入全局槽并返回 JSON 字符串
local function doExport()
  local json = buildExportJson()
  if TheoTown.getFileStorage then
    local ok, fs = pcall(TheoTown.getFileStorage)
    if ok and type(fs) == 'table' then
      fs[EXPORT_SLOT] = json
      fs[EXPORT_SLOT .. 'At'] = os.date and os.date('%Y-%m-%d %H:%M:%S') or ''
    end
  end
  return json
end

local exportDialog = nil
local function openExportPage()
  if exportDialog and exportDialog.content and exportDialog.content:isValid() then return end
  local st = getStore()
  local dlg = createDraggableWindow{
    title='数据保存与导出', width=640, height=430,
    pause=false, onClose=function() exportDialog=nil end,
  }
  exportDialog = dlg
  local c = dlg.content

  local t = c:addLabel{ x=14, y=10, width=500, height=30, text='数据保存与导出' }
  if Font and Font.BIG then t:setFont(Font.BIG) end
  local cityName = City.getName and City.getName() or '当前城市'
  c:addLabel{ x=14, y=44, width=600, height=22,
              text='存档：' .. cityName .. '　（数据随本存档自动保存）' }
  c:addLabel{ x=14, y=72, width=600, height=44,
              text='保存：所有数值存于本存档，切换存档互不影响。\n导出：点下方按钮或控制台执行 econ_export，可得到完整 JSON 文本。' }

  local statusLbl = c:addLabel{ x=14, y=130, width=600, height=40, text='' }

  -- 导出并刷新状态
  c:addButton{ x=14, y=180, width=200, height=40, text='⤓ 导出到全局槽',
    onClick=function()
      local json = doExport()
      statusLbl:setText('已导出 ' .. #json .. ' 字符；控制台执行 econ_export 可查看完整 JSON')
    end,
  }
  c:addButton{ x=226, y=180, width=200, height=40, text='▣ 查看导出摘要',
    onClick=function()
      local n = #(st.companies or {})
      local h = #(st.history and st.history.GDP or {})
      statusLbl:setText(string.format('公司 %d 家 · 历史 %d 月 · 货物种类 %d',
        n, h, (st.demand and #st.demand) or 0))
    end,
  }
  c:addLabel{ x=14, y=240, width=600, height=90,
              text='说明：\n· 控制台命令 econ_export 返回完整 JSON 字符串，长按可复制。\n· 导出同时写入游戏全局文件存储槽，换存档/重启后仍可取回。\n· 保存与导出均不修改游戏本身的金钱与人口。' }

  c:addButton{ x=506, y=360, width=120, height=40, text='返回',
    onClick=function() dlg.close() end,
  }
end

--------------------------------------------------------------------------------
-- 4. 入口与生命周期事件
--------------------------------------------------------------------------------

-- 前向声明：入口按钮函数（供 enterCity 的 postpone 兜底调用）
local addEconomyButton

function script:enterCity()
  -- init 阶段城市数据可能尚未就绪，故延迟到进入城市时初始化
  seedHistory()
  computeIndicators()
  -- 顺序：需求先初始化，公司诞生三条件需要读取市场需求；之后证券、UI
  ensureDemand()      -- 需求数据独立于 UI 存在，供模块 8 的月度 tick 决策使用
  ensureCompanies()   -- 公司数据独立于 UI 存在，供模块 8 的月度 tick 决策使用
  ensureSecurities()  -- 证券市场数据独立于 UI 存在
  -- buildCityGUI 因缓存可能不触发，下一帧兜底注入入口按钮
  TheoTown.postpone(addEconomyButton, 150)
end

function script:nextMonth()
  pushHistory()   -- 先滚动历史序列（内部已重算指标）
  monthlyTick()   -- 再执行公司/证券/需求的月度决策
end

-- 城市 GUI 入口按钮（胶水代码，不属于已确认的页面布局）
-- 注意：官方文档说明 buildCityGUI 因 GUI 缓存不一定每次进城都触发，
--       因此 enterCity 里也会用 postpone 兜底再调用一次本函数。
addEconomyButton = function()
  if GUI.get('tt_econ_entry') then return true end
  local root = GUI.getRoot()
  if not root then return false end
  -- 位置：左侧原生工具栏第 6 格（用户红框指定）。每格间距 28 GUI 单位：
  --   y=0/28/56/84/112 是原生 5 个图标，第 6 格 y=140 即红框处。
  --   x 为正数表示距左边缘，避免负数把按钮推到屏幕外。
  -- 内置图标：优先经济相关常量，不存在则回退到已验证的 Icon.CITY（避免用不存在的常量报错）
  local econIcon = Icon.MONEY or Icon.ECONOMY or Icon.CITY
  root:addButton{
    id = 'tt_econ_entry',
    x = 4, y = 140, width = 28, height = 28,
    icon = econIcon,
    onClick = function(self)
      GUI.createMenu{
        source = self,
        actions = {
          { text='统计指标', onClick=function() openStatsList() end },
          { text='经济图表', onClick=function() openChartPage() end },
          { text='公司列表', onClick=function() openCompanyList() end },
          { text='证券市场', onClick=function() openMarketList() end },
          { text='需求系统', onClick=function() openDemandPage() end },
          { text='经济日志', onClick=function() openEconomicLog() end },
          { text='⤓ 保存与导出', onClick=function() openExportPage() end },
          { text='⚙ 界面设置', onClick=function() openUiSettings() end },
        },
      }
    end,
  }
  return true
end

function script:buildCityGUI()
  addEconomyButton()
end

-- 启动诊断：确认脚本确实被游戏加载（重启后应弹出一次）
function script:init()
  Debug.toast('经济模组已加载')
end

-- 控制台入口：econ（统计指标）/ chart（经济图表）
TheoTown.registerCommand('econ', function()
  openStatsList()
  return '已打开统计指标列表'
end)

TheoTown.registerCommand('chart', function()
  openChartPage()
  return '已打开经济指标走势图'
end)

TheoTown.registerCommand('company', function()
  openCompanyList()
  return '已打开公司列表'
end)

TheoTown.registerCommand('network', function()
  openNetworkPage(centerCompanyId())
  return '已打开公司关系网络'
end)

TheoTown.registerCommand('market', function()
  openMarketList()
  return '已打开证券市场'
end)

TheoTown.registerCommand('demand', function()
  openDemandPage()
  return '已打开需求系统'
end)

TheoTown.registerCommand('log', function()
  openEconomicLog()
  return '已打开经济日志'
end)

TheoTown.registerCommand('ui', function()
  openUiSettings()
  return '已打开界面设置（统一缩放）'
end)

TheoTown.registerCommand('export', function()
  openExportPage()
  return '已打开数据保存与导出'
end)

-- 控制台导出：返回完整 JSON 字符串（可复制），并写入全局文件存储槽兜底
TheoTown.registerCommand('econ_export', function()
  return doExport()
end)

-- 控制台导出摘要：仅输出关键统计，便于快速核对
TheoTown.registerCommand('econ_export_summary', function()
  local st = getStore()
  return string.format('城市=%s 公司=%d 历史=%d月 缩放=%.0f%%',
    (City.getName and City.getName() or ''), #(st.companies or {}),
    #(st.history and st.history.GDP or {}), getUiScale() * 100)
end)
