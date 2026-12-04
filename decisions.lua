--[[
  城市经济系统扩展模组 —— 公司决策模块（独立脚本）
  ---------------------------------------------------------------------------
  本文件是 main.json 中的独立 script draft，与 economy.lua 并列加载。
  职责：处理公司的内部 / 外部经营决策，每次决策写入经济日志，并带冷却期。

  通信方式（Lua 全局变量跨脚本可见）：
    - 本模块暴露 _G.TT_ECON_DECISIONS = { run = function(st, ctx) end }
    - economy.lua 在每月 tick 调用 TT_ECON_DECISIONS.run(st, ctx)，ctx 提供：
        ctx.log(text)                  写经济日志
        ctx.fmt(n)                     数值格式化
        ctx.noise(x, y)                确定性随机 0~1
        ctx.day()                      当前绝对天数（City.getAbsoluteDay）
        ctx.displayName(co)            公司显示名（含破产后缀）
        ctx.formatNumber(n)            数值格式化（带千分位）
    - 决策全部为模内推演，不修改游戏真实金钱（沿用模拟资金池 st.simCash）。

  决策清单：
    内部：裁员 / 招人 / 发行债券 / 融资
    外部：上市 / 退市 / 发起采购 / 贷款 / 发起合作 / 拒绝合作 / 收购 / 拒绝被收购
  冷却期：每次决策后 30~1095 天（1 个月 ~ 3 年，随机）。

  随机偏移函数 decisionRoll：对比自身与候选公司条件选最优，叠加随机变量模拟
  决策偶然失误 / 成功（真实世界决策并非总最优）。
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

-- 决策冷却上下限（天）：1 个月 ~ 3 年
local COOLDOWN_MIN_DAYS = 30
local COOLDOWN_MAX_DAYS = 1095

--------------------------------------------------------------------------------
-- 随机偏移决策函数：在候选中按「适配分 + 随机扰动」选最优。
-- scoreFn(company) 返回基础适配分；noise 越大扰动越大，模拟偶然失误/成功。
--------------------------------------------------------------------------------
local function decisionRoll(ctx, candidates, scoreFn, seed)
  if not candidates or #candidates == 0 then return nil end
  local best, bestScore = nil, -math.huge
  for i, cand in ipairs(candidates) do
    local base = num(scoreFn(cand))
    -- 随机变量：±(noise×spread)，spread 为偏移幅度（默认取基础分的 40%）
    local spread = math.max(1, math.abs(base) * 0.4)
    local jitter = (num(ctx.noise(seed + i * 7, 211)) - 0.5) * 2 * spread
    local total = base + jitter
    if total > bestScore then
      bestScore = total
      best = cand
    end
  end
  return best, bestScore
end

-- 冷却期：随机 30~1095 天
local function nextCooldown(ctx, seed)
  local span = COOLDOWN_MAX_DAYS - COOLDOWN_MIN_DAYS
  return COOLDOWN_MIN_DAYS + math.floor(num(ctx.noise(seed, 307)) * (span + 1))
end

-- 公司适配分：综合净资产 / 盈利率 / 营收 / 员工规模，用于择优决策
local function fitness(co)
  local f = co.finance or {}
  return num(f.equity) * 0.001 + num(f.profit) * 50
       + num(f.revenue) * 0.0005 + num(co.staff) * 0.2
end

--------------------------------------------------------------------------------
-- 内部决策：返回日志文本或 nil
--------------------------------------------------------------------------------
local function internalDecision(st, co, ctx, day)
  local f = co.finance or {}
  local seed = num(co.seed) + day * 0.13
  local roll = num(ctx.noise(seed, 401))

  -- 1) 裁员：亏损且员工过多时裁撤，降低营收但改善利润
  if f.profit < -5 and num(co.staff) > 10 and roll < 0.35 then
    local cut = math.max(1, math.floor(num(co.staff) * (0.05 + num(ctx.noise(seed, 411)) * 0.1)))
    co.staff = math.max(0, num(co.staff) - cut)
    -- 被裁员工进入 1~2 年失业缓冲
    local years = 12 + math.floor(num(ctx.noise(seed, 413)) * 13)  -- 12~24 月
    st.unemploymentBuffer = st.unemploymentBuffer or {}
    st.unemploymentBuffer[#st.unemploymentBuffer + 1] = { count=cut, untilMonth=num(st.month) + years }
    return string.format('%s 内部决策：裁员 %d 人（%d 个月待业缓冲），聚焦降本', ctx.displayName(co), cut, years)
  end

  -- 2) 招人：盈利且营收增长时扩招
  if f.profit > 8 and roll > 0.7 then
    local add = math.max(1, math.floor(num(co.staff) * (0.05 + num(ctx.noise(seed, 421)) * 0.1)))
    co.staff = num(co.staff) + add
    return string.format('%s 内部决策：扩招 %d 人，扩大经营规模', ctx.displayName(co), add)
  end

  -- 3) 发行债券：稳健上市公司融资（模内约定，走债券系统）
  if co.listed and f.equity > 0 and f.profit > 3 and roll > 0.55 then
    local principal = math.floor(num(f.revenue) * 0.3)
    st.bonds = st.bonds or {}
    st.bonds[#st.bonds + 1] = {
      id = string.format('bond_%04d_%d', num(st.companySeq), st.month or 0),
      companyId = co.id, principal = principal, face = 1000,
      coupon = 3 + math.floor(num(ctx.noise(seed, 431)) * 6),  -- 3%~8%
      term = 12 + math.floor(num(ctx.noise(seed, 433)) * 25),   -- 12~36 月
      issuedMonth = st.month or 0, price = 1000,
    }
    return string.format('%s 内部决策：发行债券募资 %s', ctx.displayName(co), ctx.fmt(principal))
  end

  -- 4) 融资：权益偏低时增发（与 economy.lua 的融资决策互补，这里作为独立模块版本）
  if f.profit > 5 and f.equity < num(f.revenue) * 1.2 and roll > 0.5 then
    local raise = math.floor(num(f.revenue) * 0.4)
    f.equity = num(f.equity) + raise
    return string.format('%s 内部决策：股权融资 %s，补充净资产', ctx.displayName(co), ctx.fmt(raise))
  end

  return nil
end

--------------------------------------------------------------------------------
-- 外部决策：返回日志文本或 nil
--------------------------------------------------------------------------------
local function externalDecision(st, co, ctx, day)
  local f = co.finance or {}
  local seed = num(co.seed) + day * 0.17
  local roll = num(ctx.noise(seed, 501))
  local others = {}
  for _, other in ipairs(st.companies) do
    if other ~= co and other.status == 'active' then others[#others + 1] = other end
  end

  -- 1) 上市：达标且未上市
  if not co.listed and num(f.equity) > num(f.revenue) * 2.5 and num(f.revenue) > 150000 then
    co.listed = true
    co.price = math.floor((30 + num(ctx.noise(num(co.seed), 61)) * 120) * 100) / 100
    co.shares = co.shares or 1000
    co.closes = {}
    for k = 1, 40 do co.closes[k] = co.price end
    co.openPrice = co.price
    co.valuation = math.floor(co.price * co.shares * 1.1)
    co.changePct = 0
    return string.format('%s 外部决策：达到标准，正式上市', ctx.displayName(co))
  end

  -- 2) 退市：长期亏损且已上市
  if co.listed and f.profit < -15 and num(co.lossMonths) >= 6 and roll < 0.4 then
    co.listed = false
    return string.format('%s 外部决策：长期亏损，主动退市', ctx.displayName(co))
  end

  -- 3) 发起采购：择优选择供应商（对比条件 + 随机偏移）
  if #others > 0 and f.profit > 0 and roll > 0.75 then
    local supplier = decisionRoll(ctx, others, function(o)
      return num(o.finance and o.finance.revenue) * 0.001 + num(o.finance and o.finance.profit) * 10
    end, seed)
    if supplier then
      local amount = math.floor(num(f.revenue) * (0.05 + num(ctx.noise(seed, 511)) * 0.1))
      f.equity = num(f.equity) - amount * 0.1   -- 采购成本轻微侵蚀净资产
      return string.format('%s 外部决策：向 %s 发起采购 ¤%s（择优+随机偏移）',
        ctx.displayName(co), ctx.displayName(supplier), ctx.fmt(amount))
    end
  end

  -- 4) 贷款：现金紧张时借款
  if f.profit < 0 and num(f.debt) < num(f.equity) * 2 and roll < 0.45 then
    local loan = math.floor(num(f.revenue) * 0.3)
    f.debt = num(f.debt) + loan
    f.equity = num(f.equity) + loan * 0.8
    return string.format('%s 外部决策：申请流动资金贷款 %s', ctx.displayName(co), ctx.fmt(loan))
  end

  -- 5) 发起合作：择优选择合作伙伴（对比条件 + 随机偏移）
  if #others > 0 and f.profit > 3 and roll > 0.6 then
    local partner = decisionRoll(ctx, others, function(o)
      return num(o.finance and o.finance.equity) * 0.001 + num(o.finance and o.finance.profit) * 15
    end, seed)
    if partner then
      co.relations = co.relations or {}
      co.relations[partner.id] = 'partner'
      local gain = math.floor(num(f.revenue) * 0.02)
      f.equity = num(f.equity) + gain
      return string.format('%s 外部决策：与 %s 建立合作，协同收益 %s（择优+随机偏移）',
        ctx.displayName(co), ctx.displayName(partner), ctx.fmt(gain))
    end
  end

  -- 6) 拒绝合作：被请求合作时按自身条件拒绝（随机偏移择优）
  if #others > 0 and f.profit < 0 and roll < 0.35 then
    local reject = decisionRoll(ctx, others, function(o)
      return -num(o.finance and o.finance.profit) * 10   -- 对方越差越倾向拒绝
    end, seed)
    if reject then
      return string.format('%s 外部决策：拒绝与 %s 的合作请求（择优+随机偏移）',
        ctx.displayName(co), ctx.displayName(reject))
    end
  end

  -- 7) 收购：强势公司收购体量小且弱的对手（择优 + 随机偏移）
  if num(f.equity) > 500000 and f.profit > 10 and #others > 0 and roll > 0.8 then
    local targets = {}
    for _, o in ipairs(others) do
      local of = o.finance or {}
      if num(of.equity) < num(f.equity) * 0.15 and num(of.profit) < 0 then
        targets[#targets + 1] = o
      end
    end
    local target = decisionRoll(ctx, targets, function(o)
      return -num(o.finance and o.finance.equity) * 0.01 + num(o.finance and o.finance.profit) * -20
    end, seed)
    if target then
      f.equity = num(f.equity) + num(target.finance and target.finance.equity) * 0.5
      target.status = 'acquired'
      return string.format('%s 外部决策：发起收购，%s 被并入（择优+随机偏移）',
        ctx.displayName(co), ctx.displayName(target))
    end
  end

  -- 8) 拒绝被收购：按自身盈利状况决定（盈利好则拒绝）
  if num(f.profit) > 15 and #others > 0 and roll < 0.5 then
    local bidder = decisionRoll(ctx, others, function(o)
      return num(o.finance and o.finance.equity) * 0.001   -- 出价越高越可能被考虑
    end, seed)
    if bidder then
      return string.format('%s 外部决策：经营良好，拒绝 %s 的收购要约',
        ctx.displayName(co), ctx.displayName(bidder))
    end
  end

  return nil
end

--------------------------------------------------------------------------------
-- 主入口：每月由 economy.lua 调用，处理所有到冷却期的公司决策。
-- 返回本次产生的日志文本数组（由调用方写入经济日志）。
--------------------------------------------------------------------------------
local function run(st, ctx)
  local logs = {}
  if not st or not st.companies then return logs end
  local day = num(ctx.day())
  for _, co in ipairs(st.companies) do
    if co.status == 'active' then
      local ready = day >= num(co.decisionCooldownUntil)
      if ready then
        -- 内部 / 外部决策各尝试一次；两类可同时发生，按模块顺序记录
        local inLog = internalDecision(st, co, ctx, day)
        if inLog then logs[#logs + 1] = inLog end
        local exLog = externalDecision(st, co, ctx, day)
        if exLog then logs[#logs + 1] = exLog end
        -- 无论是否产生决策都设置冷却期（避免每月反复触发）
        co.decisionCooldownUntil = day + nextCooldown(ctx, num(co.seed) + day)
      end
    end
  end
  return logs
end

_G.TT_ECON_DECISIONS = { run = run, decisionRoll = decisionRoll }
