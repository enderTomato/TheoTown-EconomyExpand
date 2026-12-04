--[[
  城市经济系统扩展模组 —— 四方联动市场闭环（独立脚本 market.lua）
  ===========================================================================
  本文件是 main.json 中的独立 script draft，与 economy.lua 协同加载。
  职责：把「公司工资 → 消费 → 需求 → 公司盈利 → 工资」与
        「玩家建设 → 供给 → 价格 → 盈利」两条链路组成一个**带负反馈闭环**市场。

  通信方式（Lua 全局跨脚本可见）：
    _G.TT_ECON_MARKET = {
      tick        = function(st, ctx) end,        -- 每月由 economy.monthlyTick 调用
      priceFactor = function(st, industry) end,  -- 行业类别均价乘子（1=中性，供盈利计算）
      goodsPrice  = function(st, industry) end,  -- 行业类别均价（价格指数）
      avgWage     = function(st) end,            -- 全城平均工资
      transform   = function(st, ctx) end,       -- 转型判定（由 tick 内部调用，可单独调试）
    }
  ctx 提供：log(text) / fmt(n) / noise(x,y) / day() / displayName(co)

  —— 为什么必须是「负反馈」闭环 ——
  用户最初的设想「工资↑→消费↑→需求↑→盈利↑→工资↑」是**纯正反馈**，会形成
  工资-价格螺旋、无限膨胀至上限。真实市场靠负反馈收敛：
    玩家建设↑ → 自产 pro↑ → 供给/需求比↑ → 价格↓ → 利润率↓ → 工资↓
  另外还有三条约束抑制发散：
    失业率高 → 工资涨不动；CPI 高 → 实际消费力下降；价格高 → 需求回落。
  正反馈 + 负反馈 + 约束 三者共同作用，才能让市场收敛到一个动态均衡。

  月度顺序（在 economy.monthlyTick 最前调用）：
    1 价格更新（用上一月 pro/need 供需比定价）
    2 公司平均工资更新（受盈利、失业率影响）
    3 消费系数更新（工资 / CPI）
    4 需求传导（need = 基准需求 × 消费系数 × 价格弹性）
    5 转型判定（亏损 + 冷却到期 + 有更优行业 → 概率转型）
  之后 economy 再跑公司财务/证券/需求，形成完整闭环。
]]

local function num(v)
  if type(v) == 'number' and v == v then return v end
  return 0
end

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- ctx.noise 原始值域是 [-1,1]（官方 City.noise），这里统一转 [0,1] 供概率判断，
-- 避免像收入模型早期那样把 [-1,1] 当 [0,1] 用导致概率失真。
local function r01(ctx, x, y)
  return clamp((num(ctx.noise(x, y)) + 1) / 2, 0, 1)
end

-- 行业 → 需求类别（与 economy.lua 的 INDUSTRY_DEMAND_MAP 保持同步）
local IND_CAT = {
  ['科技']='生产', ['制造']='生产', ['建筑']='生产', ['金融']='生产', ['能源']='生产',
  ['农业']='食物', ['物流']='食物', ['商业']='服饰', ['服务']='娱乐', ['文化']='娱乐',
}
local IND_LIST = {'科技','制造','商业','金融','能源','服务','物流','文化','建筑','农业'}

-- ==== 可调参数（集中在此，便于平衡）====
local PRICE_SUPPLY_K = 0.50   -- 供给过剩对价格的压制强度（越大价格越敏感）
local PRICE_SMOOTH   = 0.30   -- 价格向目标收敛速度
local PRICE_MIN, PRICE_MAX = 0.30, 2.50
local WAGE_SMOOTH    = 0.30   -- 平均工资向目标收敛速度
local WAGE_BASE_FALLBACK = 1500  -- 无收入模型时的工资基准兜底
local WAGE_PROFIT_K  = 0.40   -- 盈利对工资的拉动系数
local WAGE_UNE_K     = 0.40   -- 失业率对工资的压制系数
local CONSUME_MIN, CONSUME_MAX = 0.75, 1.30   -- 收紧限幅：过宽的消费系数会让 GDP 大幅摆动
local CONSUME_CPI_K  = 0.30   -- CPI 对实际消费力的侵蚀
local DEMAND_PRICE_K = 0.40   -- 价格对需求的弹性（价格越高需求越低）
local TRANSFORM_LOSS_THRESHOLD = -3    -- 利润率低于此才考虑转型
local TRANSFORM_SCORE_MARGIN   = 0.15  -- 目标行业需比当前高出的适配分差
local TRANSFORM_COOLDOWN_MIN, TRANSFORM_COOLDOWN_MAX = 360, 1080  -- 天（1~3 年）
local TRANSFORM_COST_RATE = 0.08       -- 重组成本占净资产比例

-- 类别名 → 类别索引
local function catIndexOf(catName)
  if type(GOODS_CATEGORIES) ~= 'table' then return nil end
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    if cat.name == catName then return ci end
  end
  return nil
end

-- 懒初始化市场状态（按存档隔离，存于 st.marketState）
local function ensureMarket(st)
  st.marketState = st.marketState or {}
  local ms = st.marketState
  ms.goods = ms.goods or {}
  if type(GOODS_CATEGORIES) == 'table' then
    for ci, cat in ipairs(GOODS_CATEGORIES) do
      for gi = 1, #cat.goods do
        local key = tostring(ci) .. '_' .. tostring(gi)
        if not ms.goods[key] then ms.goods[key] = { price = 1, prev = 1 } end
      end
    end
  end
  ms.consumeIndex = num(ms.consumeIndex)
  if ms.consumeIndex <= 0 then ms.consumeIndex = 1 end
  ms.avgWage = num(ms.avgWage)
  return ms
end

-- 某类别下所有货物的平均价格指数
local function catAvgPrice(ms, ci)
  if type(GOODS_CATEGORIES) ~= 'table' then return 1 end
  local cat = GOODS_CATEGORIES[ci]
  if not cat then return 1 end
  local sum, n = 0, 0
  for gi = 1, #cat.goods do
    local g = ms.goods[tostring(ci) .. '_' .. tostring(gi)]
    if g then sum = sum + num(g.price); n = n + 1 end
  end
  if n == 0 then return 1 end
  return sum / n
end

--------------------------------------------------------------------------------
-- 供 economy 盈利计算查询：行业所属类别的均价乘子（1=中性）
--------------------------------------------------------------------------------
local function priceFactor(st, industry)
  local ms = st.marketState
  if not ms or not ms.goods then return 1 end
  local ci = catIndexOf(IND_CAT[industry])
  if not ci then return 1 end
  return clamp(catAvgPrice(ms, ci), 0.45, 1.60)
end

local function goodsPrice(st, industry)
  local ms = st.marketState
  if not ms or not ms.goods then return 1 end
  local ci = catIndexOf(IND_CAT[industry])
  if not ci then return 1 end
  return catAvgPrice(ms, ci)
end

local function avgWage(st)
  local ms = st.marketState
  return ms and num(ms.avgWage) or 0
end

-- 行业景气度（与 economy 同逻辑：1 - 需求缺口率），用于转型择优
local function industryProsperity(st, industry)
  local ci = catIndexOf(IND_CAT[industry])
  if not ci then return 0.6 end
  local cat = GOODS_CATEGORIES[ci]
  local need, gap = 0, 0
  for gi = 1, #cat.goods do
    local d = st.demand and st.demand[ci] and st.demand[ci][tostring(ci) .. '_' .. tostring(gi)]
    if d then
      need = need + num(d.need)
      gap = gap + math.max(0, num(d.need) - num(d.hold))
    end
  end
  return 1 - clamp(gap / math.max(need, 1), 0, 1)
end

--------------------------------------------------------------------------------
-- 1) 价格更新：供给/需求比 → 目标价格 → 平滑收敛
--    供给 = 自产 + 进口。玩家建设提高自产 → 供给过剩 → 价格下跌。
--------------------------------------------------------------------------------
local function updatePrices(st, ms)
  if type(GOODS_CATEGORIES) ~= 'table' or not st.demand then return end
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    for gi = 1, #cat.goods do
      local key = tostring(ci) .. '_' .. tostring(gi)
      local g = ms.goods[key]
      local d = st.demand[ci] and st.demand[ci][key]
      if g and d then
        local need = math.max(num(d.need), 1)
        local supply = num(d.pro) + num(d.imp)
        local ratio = supply / need                      -- >1 供过于求，<1 供不应求
        local target = clamp(1 - PRICE_SUPPLY_K * (ratio - 1), PRICE_MIN, PRICE_MAX)
        g.prev = num(g.price)
        g.price = clamp(num(g.price) + (target - num(g.price)) * PRICE_SMOOTH, PRICE_MIN, PRICE_MAX)
      end
    end
  end
end

--------------------------------------------------------------------------------
-- 2) 公司平均工资更新：基准(全城人均月收入) × 行业系数 × 盈利拉动 × 失业压制
--    每家公司写 co.avgWage（月薪），并汇总全城加权平均到 ms.avgWage。
--    注：st.wageModel.pci 是**年化**人均收入（由 GDP×劳动份额÷人口 校准），
--    公司平均工资按月发放，故先 ÷12 再乘行业/盈利系数。
--------------------------------------------------------------------------------
local function monthlyBaseWage(st)
  local pci = num(st.wageModel and st.wageModel.pci) / 12
  if pci <= 0 then pci = WAGE_BASE_FALLBACK end
  return pci
end

local function updateWages(st, ms)
  local baseWage = monthlyBaseWage(st)
  -- 收入模型尚未就绪（空城 / 首月未结算）时不要用兜底值硬算，
  -- 否则会给 co.avgWage 灌入一个虚高初值，之后要十几月才能收敛。
  local pciRaw = num(st.wageModel and st.wageModel.pci)
  if pciRaw <= 0 and num(ms.avgWage) <= 0 then return end
  local une = clamp(num(st.indicators and st.indicators.UNE), 0, 1)
  local totalStaff, totalWage = 0, 0
  for _, co in ipairs(st.companies or {}) do
    if co.status == 'active' then
      local f = co.finance or {}
      local indF = (type(INDUSTRY_WAGE_FACTOR) == 'table' and INDUSTRY_WAGE_FACTOR[co.industry]) or 1
      local target = baseWage * indF
                     * clamp(1 + num(f.profit) / 100 * WAGE_PROFIT_K, 0.55, 1.90)
                     * clamp(1 - une * WAGE_UNE_K, 0.60, 1.00)
      if num(co.avgWage) <= 0 then co.avgWage = math.floor(target) end
      co.avgWage = math.floor(num(co.avgWage) + (target - num(co.avgWage)) * WAGE_SMOOTH)
      local staff = num(co.staff)
      totalStaff = totalStaff + staff
      totalWage = totalWage + num(co.avgWage) * staff
    end
  end
  if totalStaff > 0 then
    ms.avgWage = totalWage / totalStaff
  elseif ms.avgWage <= 0 then
    ms.avgWage = baseWage
  end
end

--------------------------------------------------------------------------------
-- 3) 消费系数：全城均薪 / 基准 × (1 - CPI 侵蚀)，限幅
--------------------------------------------------------------------------------
local function updateConsume(st, ms)
  local baseWage = monthlyBaseWage(st)
  local cpi = num(st.price and st.price.cpi)
  local cpiDrag = clamp((cpi / 100 - 1) * CONSUME_CPI_K, 0, 0.30)
  local ratio = ms.avgWage / math.max(baseWage, 1)
  ms.consumeIndex = clamp(ratio * (1 - cpiDrag), CONSUME_MIN, CONSUME_MAX)
end

--------------------------------------------------------------------------------
-- 4) 需求传导：need = 基准需求 × 消费系数 × 价格弹性
--    首次记录 baseNeed（初始需求），此后仅按系数伸缩，避免基线漂移。
--------------------------------------------------------------------------------
local function applyDemand(st, ms)
  if type(GOODS_CATEGORIES) ~= 'table' or not st.demand then return end
  for ci, cat in ipairs(GOODS_CATEGORIES) do
    for gi = 1, #cat.goods do
      local key = tostring(ci) .. '_' .. tostring(gi)
      local g = ms.goods[key]
      local d = st.demand[ci] and st.demand[ci][key]
      if g and d then
        if num(d.baseNeed) <= 0 then d.baseNeed = num(d.need) end
        local priceDemand = clamp(1 - (num(g.price) - 1) * DEMAND_PRICE_K, 0.65, 1.30)
        d.need = math.max(1, num(d.baseNeed) * ms.consumeIndex * priceDemand)
      end
    end
  end
end

--------------------------------------------------------------------------------
-- 5) 转型判定：亏损 + 冷却到期 + 存在「不同类别」的更优行业 → 概率转型
--    转型有重组成本（侵蚀净资产并部分转债务），冷却 1~3 年，避免行业频繁乱跳。
--------------------------------------------------------------------------------
local function transformPass(st, ms, ctx)
  local logs = {}
  local day = num(ctx.day())
  for _, co in ipairs(st.companies or {}) do
    local f = co.finance or {}
    if co.status == 'active' and num(f.profit) < TRANSFORM_LOSS_THRESHOLD then
      if day >= num(co.transformCooldownUntil) then
        local curCat = IND_CAT[co.industry]
        local curScore = industryProsperity(st, co.industry) * priceFactor(st, co.industry)
        local bestInd, bestScore = nil, curScore
        for _, ind in ipairs(IND_LIST) do
          -- 只考虑「不同需求类别」的行业：同类别景气相同，转型无意义
          if IND_CAT[ind] ~= curCat then
            local sc = industryProsperity(st, ind) * priceFactor(st, ind)
            if sc > bestScore + TRANSFORM_SCORE_MARGIN then
              bestScore = sc
              bestInd = ind
            end
          end
        end
        if bestInd then
          local lossDepth = clamp(-num(f.profit) / 20, 0, 1)
          local p = 0.25 + lossDepth * 0.45      -- 亏得越深，转型意愿越强
          if r01(ctx, num(co.seed) + day * 0.19, 601) < p then
            local old = co.industry
            local cost = math.floor(math.max(0, num(f.equity)) * TRANSFORM_COST_RATE)
            co.industry = bestInd
            f.equity = num(f.equity) - cost
            f.debt = num(f.debt) + math.floor(cost * 0.5)   -- 部分重组成本转为债务
            co.transformCooldownUntil = day + TRANSFORM_COOLDOWN_MIN
              + math.floor(r01(ctx, num(co.seed) + day, 607)
                           * (TRANSFORM_COOLDOWN_MAX - TRANSFORM_COOLDOWN_MIN))
            -- 重组后轻装上阵：利润率小幅回升，给新行业一个启动缓冲
            f.profit = clamp(num(f.profit) + 3, -12, 6)
            logs[#logs + 1] = string.format(
              '%s 因「%s」行业持续承压（利润率 %.1f%%），转型进入「%s」；重组成本 %s',
              ctx.displayName(co), old, num(f.profit) - 3, bestInd, ctx.fmt(cost))
          end
        end
      end
    end
  end
  return logs
end

--------------------------------------------------------------------------------
-- 主入口：每月由 economy.monthlyTick 在其它结算之前调用
--------------------------------------------------------------------------------
local function tick(st, ctx)
  if not st or type(GOODS_CATEGORIES) ~= 'table' then return {} end
  ctx = ctx or {}
  local ms = ensureMarket(st)
  updatePrices(st, ms)
  updateWages(st, ms)
  updateConsume(st, ms)
  applyDemand(st, ms)
  local logs = transformPass(st, ms, ctx)
  ms.month = num(st.month)
  if ctx.log then
    for _, t in ipairs(logs) do ctx.log(t) end
  end
  return logs
end

_G.TT_ECON_MARKET = {
  tick        = tick,
  priceFactor = priceFactor,
  goodsPrice  = goodsPrice,
  avgWage     = avgWage,
  transform   = function(st, ctx) return transformPass(st, ensureMarket(st), ctx or {}) end,
}
