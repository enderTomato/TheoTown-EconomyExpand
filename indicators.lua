--[[
  城市经济系统扩展模组 —— 指标联动引擎（独立脚本 indicators.lua）
  ===========================================================================
  本文件是 main.json 中的独立 script draft，与 economy.lua 协同加载。
  职责：以 **GDP 为核心输出**，把 CPI / PCI / MED / GINI 四个指标与 GDP 绑成
        一个带负反馈的闭环，并由 GDP 带动 PPI / UNE / EMP 同步更新。

  —— 为什么需要这个引擎（旧实现的三个结构性断裂）——
  ① 量级断裂：GDP 用产出法（模内单位），PCI 用抽样收入（放大 220 倍后计），
     二者相差上百倍，GDP 无法作为核心去约束任何指标。
  ② 闭环断裂：GDP 只用 CPI 做平减，CPI 用 PCI/MED 驱动，但 PCI 与 GDP 无关，
     PPI 只由岗位缺口驱动、UNE 只由岗位/人口比驱动，四个指标各算各的。
  ③ 非幂等：CPI/PPI 在打开统计页时也会漂移一次，玩家反复开页面就能把指
     数推到边界。

  —— 修复后的结构（GDP 是唯一的规模锚）——
     产出法 → GDP ─┬─→ 劳动报酬池 = GDP × 劳动份额 → PCI（均值校准）
                   │                                    ├→ MED（保持中位/均值比）
                   │                                    └→ GINI（分布形状，不变量）
                   ├─→ 失业（结构性 + 周期性）→ 收入分布抽样 → 回到 PCI/MED/GINI
                   ├─→ PPI（GDP 增速 + CPI 成本传导 + 供给缺口）
                   └─→ CPI（人均产出缺口 + 供给缺口 + 均值回归）→ 下月 GDP 平减

  关键点：GDP 决定「总收入规模」，收入模型只决定「分配形状」。这样
  GDP↑ → PCI↑ → 消费↑ → GDP↑ 的正反馈，与 CPI 平减 / 价格回落 / 失业上升
  的负反馈相互抵消，闭环收敛而不是发散。

  通信方式（Lua 全局跨脚本可见）：
    _G.TT_ECON_INDICATORS = {
      compute = function(st, raw, advance) -> ind, meta end,
    }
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

--------------------------------------------------------------------------------
-- 可调参数（集中在此，便于平衡；改动会同时影响 GDP 与全部派生指标）
--------------------------------------------------------------------------------

-- 分配与规模
IND_LABOR_SHARE     = 0.55   -- 劳动报酬占 GDP 份额（居民收入 = GDP × 该值）
IND_GDP_CASH_RATE   = 0.003  -- 月度 GDP 转入模拟资金池的比例（居民收入部分）

-- CPI（居民消费价格指数）
-- 用「人均产出环比增速」而非「相对趋势的偏离」：趋势追赶很慢，偏离会长期
-- 累积，一次性扩张（玩家连片建设）会把指数推到边界；增速只在变化当期推
-- 一次，之后自然回落，更接近真实物价的脉冲式反应。
IND_CPI_K_GAP       = 0.60   -- 人均产出增速 → 需求压力
IND_CPI_G           = 0.05   -- 人均产出增速截断（月 ±5%）
IND_CPI_SMOOTH      = 0.35   -- 增速的 EMA 平滑（压低单月跳变对物价的冲击）
-- 供给缺口主要由 PPI 承担：若 CPI 也重压供给缺口，TheoTown 岗位天然少于人口
-- 会让 CPI 长期单向跌破 100（实测均衡点 76）。这里只留极小的结构项。
IND_CPI_K_SUPPLY    = 0.0005 -- 供给缺口权重（很小）
IND_CPI_K_REVERT     = 0.010 -- 均值回归（务必保留，否则指数会单向撞边界）
IND_CPI_GINI_DRAG   = 0.30   -- 基尼对边际消费倾向的抑制

-- PPI（生产者价格指数）
-- 注意：价格传导的方向是「上游 PPI → 下游 CPI」，不能反过来把 CPI 当作
-- PPI 的驱动项（否则 CPI 长期低于 100 会永久把 PPI 拖到 80 以下）。
IND_PPI_K_GDP       = 0.50   -- GDP 增速 → 生产端需求拉动
IND_PPI_G           = 0.10   -- GDP 增速截断（月 ±10%）
IND_PPI_K_SUPPLY    = 0.002  -- 供给缺口权重
IND_PPI_K_REVERT    = 0.010  -- 均值回归

-- 就业
IND_UNE_K_GDP       = 1.20   -- GDP 增速 → 周期性失业（负相关）
IND_UNE_FLOOR       = 0.005  -- 失业率下限（充分就业）
IND_UNE_CAP         = 0.95   -- 失业率上限

-- 结构指标平滑：MED/GINI 来自离散抽样（48 个样本、每月重抽），逐月直接采用
-- 会剧烈跳动（实测中位数在 82~872 之间乱跳）。用 EMA 收敛，系数=新值权重。
IND_SMOOTH          = 0.28

-- 幂等推进
local function ensureMeta(st)
  st.indicatorMeta = st.indicatorMeta or {}
  local m = st.indicatorMeta
  m.prevGdp     = num(m.prevGdp)
  m.lastAdvance = num(m.lastAdvance)
  m.prevMed     = num(m.prevMed)
  m.prevGini    = num(m.prevGini)
  m.prevPerCap  = num(m.prevPerCap)
  m.prevOutput  = num(m.prevOutput)
  m.prevPerCapGrowth = num(m.prevPerCapGrowth)
  return m
end

--------------------------------------------------------------------------------
-- 核心：以 GDP 为核心的联动计算
--
-- raw 字段（全部由 economy.lua 采集，本引擎不调用任何 City 接口）：
--   pop, jobs, labor, buffer     —— 人口 / 岗位 / 劳动力 / 失业缓冲人数
--   output                       —— 月度产出（消费 + 商业 + 工业，已放大到 Theons 量纲）
--   pciSample, medSample, gini   —— 收入模型的「形状」结果（内部单位，未校准均值）
--   cpi, ppi                     —— 上期价格指数
--   advance                      —— 是否推进价格（仅月度 tick 为 true）
--------------------------------------------------------------------------------
local function compute(st, raw, advance)
  raw = raw or {}
  local meta = ensureMeta(st)

  local pop   = math.max(0, num(raw.pop))
  local jobs  = math.max(0, num(raw.jobs))
  local labor = math.max(0, num(raw.labor))
  local output = math.max(0, num(raw.output))

  -- 空城：全零，价格不漂移
  if pop <= 0 then
    return { GDP=0, CPI=0, PPI=0, GINI=0, PCI=0, MED=0, UNE=0, EMP=0 },
           { gdpGrowth=0 }
  end

  -- 上期价格：cpi<=0 视为首次，按 100 基准但不漂移；deflator 用上月 CPI（防同月自指）
  local cpi0 = num(raw.cpi)
  local ppi0 = num(raw.ppi)
  local firstTime = (cpi0 <= 0)
  if cpi0 <= 0 then cpi0 = 100 end
  if ppi0 <= 0 then ppi0 = 100 end
  local deflator = clamp(cpi0 / 100, 0.2, 5)

  ------------------------------------------------------------------------------
  -- 1) GDP：产出法，唯一的规模来源
  --    月度产出年化，再按价格平减。这是全模组所有金额指标的锚。
  ------------------------------------------------------------------------------
  local gdp = output * 12 / deflator

  -- 实物产出环比增速：价格与就业必须用它驱动，**不能用 GDP 增速**。
  -- 否则会形成自指：CPI 跌 → 实际 GDP 涨 → 增速为正 → 反而推高 CPI，
  -- 两者互相抵消，物价对外部扩张毫无反应（实测岗位 +55% 时 CPI 纹丝不动）。
  -- output 是未平减的实物流量，与物价解耦，才是「生产扩张」的正确信号。
  local outputGrowth = 0
  if meta.prevOutput > 0 then
    outputGrowth = clamp(output / meta.prevOutput - 1, -IND_PPI_G, IND_PPI_G)
  end

  ------------------------------------------------------------------------------
  -- 2) 就业：结构性失业（岗位缺口）+ 周期性失业（GDP 增速）+ 破产缓冲
  --    这三项共同决定失业率，失业率又反过来进入收入模型的就业判定，
  --    形成「GDP → 就业 → 收入分布 → GINI」的传导链。
  ------------------------------------------------------------------------------
  local jobGap = 1 - jobs / math.max(labor, 1)
  local structural = clamp(jobGap, 0, 1)
  local cyclical = -outputGrowth * IND_UNE_K_GDP
  local bufferRate = num(raw.buffer) / math.max(labor, 1)
  local une = clamp(structural + cyclical + bufferRate, IND_UNE_FLOOR, IND_UNE_CAP)
  local emp = 1 - une

  ------------------------------------------------------------------------------
  -- 3) 收入分布形状：把本月失业率回灌给收入模型，让抽样与显示同口径
  --    GDP → 失业 → 收入分布 → GINI/PCI/MED 的传导在这里闭合。
  ------------------------------------------------------------------------------
  local pciSample = num(raw.pciSample)
  local medSample = num(raw.medSample)
  local gini = clamp(num(raw.gini), 0, 1)
  if type(raw.incomeFn) == 'function' then
    local ok, shape = pcall(raw.incomeFn, une)
    if ok and type(shape) == 'table' then
      pciSample = num(shape.rawPci or shape.pci)
      medSample = num(shape.rawMed or shape.med)
      gini = clamp(num(shape.gini), 0, 1)
    end
  end

  ------------------------------------------------------------------------------
  -- 4) 劳动报酬池 → PCI（均值由 GDP 决定）
  --    GDP 是产出，居民拿到的是其中的劳动报酬。因此 PCI 不该由抽样自己
  --    决定绝对量级，而应由 GDP × 劳动份额 ÷ 人口 决定；抽样只提供形状。
  ------------------------------------------------------------------------------
  local incomePool = gdp * IND_LABOR_SHARE
  local pci = incomePool / pop

  -- 形状校准：抽样均值 → 1，中位数按同一比例伸缩，基尼是比值不缩放
  local shapeMean = math.max(pciSample, 1e-6)
  local shapeK = pci / shapeMean
  local med = math.max(0, medSample * shapeK)
  -- 结构指标月度平滑：抑制离散抽样噪声，让曲线连续可读
  local prevMed, prevGini = num(meta.prevMed), num(meta.prevGini)
  if prevMed > 0 then
    med = prevMed * (1 - IND_SMOOTH) + med * IND_SMOOTH
  end
  if prevGini > 0 then
    gini = prevGini * (1 - IND_SMOOTH) + gini * IND_SMOOTH
  end
  gini = clamp(gini, 0, 1)
  -- 中位数不得超过人均（否则分布形状失真）
  if med > pci then med = pci end

  ------------------------------------------------------------------------------
  -- 5) CPI：人均产出增速 → 需求压力
  --    人均产出与 PCI 同向（PCI = GDP×份额/人口），故本项等价于「实际收入
  --    增长压力」；基尼越高，边际消费倾向越低，压力被折扣。
  ------------------------------------------------------------------------------
  local perCap = output / pop           -- 人均实物产出（与 PCI 同向但不受平减自指）
  local prevPerCap = meta.prevPerCap
  local rawGrowth = 0
  if prevPerCap > 0 then
    rawGrowth = clamp(perCap / prevPerCap - 1, -IND_CPI_G, IND_CPI_G)
  end
  -- EMA 平滑：消费系数/公司盈利的短期摆动会造成人均产出跳变，
  -- 直接乘进物价会让 CPI 跟着大起大落（实测单月 GDP -10% → CPI -9%）。
  local perCapGrowth = rawGrowth
  if prevPerCap > 0 then
    perCapGrowth = meta.prevPerCapGrowth * (1 - IND_CPI_SMOOTH) + rawGrowth * IND_CPI_SMOOTH
  end
  -- demandPressure 已含 K_GAP 与基尼折扣，下面直接相加，不可再乘一次 K_GAP
  local demandPressure = perCapGrowth * IND_CPI_K_GAP
                         * (1 - IND_CPI_GINI_DRAG * clamp(gini - 0.3, 0, 0.7))

  local supplyGap = clamp(jobs / math.max(labor, 1) - 1, -0.3, 0.3)
  local cpi = cpi0
  if advance and not firstTime then
    local revert = -(cpi0 / 100 - 1)
    cpi = clamp(cpi0 * (1 + demandPressure
                          + IND_CPI_K_SUPPLY * supplyGap
                          + IND_CPI_K_REVERT * revert), 40, 400)
  end

  ------------------------------------------------------------------------------
  -- 6) PPI：生产端。GDP 增速拉动需求，供给缺口定方向（价格传导方向为 PPI→CPI，
  --    故此处不引入 CPI 项，避免下游价格反向拖累上游）。
  ------------------------------------------------------------------------------
  local ppi = ppi0
  if advance and not firstTime then
    local revert = -(ppi0 / 100 - 1)
    ppi = clamp(ppi0 * (1 + IND_PPI_K_GDP * outputGrowth
                          + IND_PPI_K_SUPPLY * supplyGap
                          + IND_PPI_K_REVERT * revert), 40, 400)
  end

  -- 写回引擎状态（供下月环比、趋势与平滑使用）
  meta.prevGdp = gdp
  meta.prevOutput = output
  meta.prevPerCap = perCap
  meta.prevPerCapGrowth = perCapGrowth
  meta.prevMed = med
  meta.prevGini = gini

  local ind = {
    GDP  = gdp,
    CPI  = cpi,
    PPI  = ppi,
    GINI = gini,
    PCI  = pci,
    MED  = med,
    UNE  = une,
    EMP  = emp,
  }
  local outMeta = {
    outputGrowth = outputGrowth,
    gdpGrowth  = outputGrowth,
    incomePool = incomePool,
    perCap     = perCap,
    perCapGrowth = perCapGrowth,
    shapeK     = shapeK,
    deflator   = deflator,
  }
  return ind, outMeta
end

_G.TT_ECON_INDICATORS = {
  compute = compute,
}
