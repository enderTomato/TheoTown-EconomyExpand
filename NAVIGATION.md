# 代码导航（NAVIGATION）

> 快速定位：想改某个功能时，先在「按功能查找」表找到对应文件与章节，再按章节标题在文件里搜索。
> 行号随改动漂移，故以**章节标题 / 函数名**为准（搜索它们比搜行号可靠）。

## 一、文件清单

| 文件 | 是否随包安装 | 职责 |
|---|---|---|
| `main.json` | 是 | 模组清单：6 个 script draft（economy / indicators / market / compat / help / decisions） |
| `economy.lua` | 是 | 主脚本：产出法采集、公司、证券、债券、需求、月度调度、全部 UI 页面、入口按钮 |
| `indicators.lua` | 是 | **指标联动引擎**：以 GDP 为核心，联动 CPI/PCI/MED/GINI，带动 PPI/UNE/EMP |
| `market.lua` | 是 | **四方联动市场闭环**：货物价格、公司平均工资、消费系数、需求传导、公司转型 |
| `decisions.lua` | 是 | 公司内部/外部经营决策（裁员/招人/发债/融资/上市/退市/采购/贷款/合作/收购…） |
| `help.lua` | 是 | 游戏内「查看说明」页（唯一说明入口，六标签导航） |
| `compat.lua` | 是 | TTEE 兼容模组检测（读取其他模组注册脚本写入的全局存储） |
| `plugin.manifest` | 是 | 导入校验清单（含 `"TTEE":"True"`） |
| `ttee_register.lua.example` | 是（模板） | 第三方兼容模组的注册脚本模板 |
| `README.md` | 否 | 安装、玩法、机制总览 |
| `DEVELOPMENT.md` | 否 | 开发字典：数据结构、函数、API 边界、扩展指南 |
| `GDP计算代码.md` | 否 | GDP 与收入/CPI 公式的可调代码整理稿 |
| `NAVIGATION.md` | 否 | 本文件 |

## 二、economy.lua 章节地图

| 章节标题（可搜索） | 内容 |
|---|---|
| `-- 0. 常量与存储` | `getStore()`、`st.*` 存档结构、所有全局常量表 |
| `-- 0b. JSON 工具` | 导出/言论用的 JSON 编解码 |
| `-- 1. GDP 与统计指标计算模型` | `computeIndicators(advance)`：采集原始数据 → 调 `indicators.lua` → 写 `st.indicators` |
| `-- 1c. 居民收入模型` | `estimateResidentIncome()`、`calcResidentWage()`、`noise01()` |
| `-- 1b. 逐建筑营收估算` | `scanBuildingEconomy()`：用官方绩效估算每栋营收 |
| `-- 2. 可复用 Canvas 绘制` | 折线图、柱状、需求分段条等绘制函数 |
| `-- 2b. 可拖动窗口` | `createDraggableWindow()`、`wrapScaled()` 缩放代理 |
| `-- 3. UI：统计指标列表页` | 统计指标页 |
| `-- 3d. 公司详情页` | `openCompanyDetail()`（含平均工资/人均营收 KPI）、`openEditCompany()`、可视化改绑 |
| `-- 3e. 公司关系网络页` | 3D 关系网络 |
| `-- 3f. 证券市场` | 列表 / 个股 / 交易 / 债券市场 |
| `-- 3g. 需求系统` | `GOODS_CATEGORIES`、`scanZones()`、`selfRateBonus()`、`ensureDemand()`、需求页 |
| `-- 3h. 月度决策` | `industryProsperity()`、`updateCompanyFinance()`、`companyDecision()`、`updateSecurities()`、`bondTick()`、`demandTick()`、`realEconomyTick()`、`marketTick()`、`monthlyTick()` |
| `-- 3y. 设定设置中心` | 经济日志 / 保存导出 / 界面设置 / 经济设定 / 兼容管理 |
| `-- 4. 入口与生命周期` | `script:init/enterCity/buildCityGUI/nextMonth/earlyTap/clickAny`、`addEconomyButton()` |

## 三、indicators.lua 章节地图

| 章节标题（可搜索） | 内容 |
|---|---|
| `-- 可调参数` | `IND_LABOR_SHARE`（劳动份额）、`IND_GDP_CASH_RATE`（资金转化）、`IND_CPI_*`、`IND_PPI_*`、`IND_UNE_*`、`IND_SMOOTH` |
| `ensureMeta()` | 初始化 `st.indicatorMeta`（上期 GDP / 人均产出 / 中位数 / 基尼） |
| `compute(st, raw, advance)` | 核心：1 GDP → 2 就业 → 3 收入形状 → 4 劳动报酬池校准 PCI/MED → 5 CPI → 6 PPI |
| `_G.TT_ECON_INDICATORS` | 对外暴露 `compute` |

### 引擎内部顺序（不可随意调换）

```
1  GDP      = 月度产出 × 12 / 上月CPI          ← 唯一规模锚
2  UNE      = 结构性(岗位缺口) + 周期性(GDP增速) + 破产缓冲
3  收入形状  = incomeFn(UNE) → 抽样 PCI/MED/GINI（固定 72 个代表性居民）
4  PCI      = GDP × 劳动份额 ÷ 人口            ← 均值由 GDP 定
   MED      = 抽样中位数 × (PCI / 抽样均值)     ← 只保留中位/均值比
5  CPI      = f(人均产出增速, 供给缺口, 基尼, 均值回归)
6  PPI      = f(GDP增速, 供给缺口, 均值回归)
```

## 四、market.lua 章节地图

| 章节标题（可搜索） | 内容 |
|---|---|
| `-- ==== 可调参数` | 价格/工资/消费/需求/转型的全部系数 |
| `ensureMarket()` | 懒初始化 `st.marketState`（按存档隔离） |
| `priceFactor()` / `goodsPrice()` | 供 economy 盈利计算查询的行业价格因子 |
| `updatePrices()` | 供需比 → 目标价格 → 平滑收敛 |
| `updateWages()` | 公司平均工资（写入 `co.avgWage`）+ 全城均薪 |
| `updateConsume()` | 消费系数（均薪 / CPI） |
| `applyDemand()` | need = 基准需求 × 消费系数 × 价格弹性 |
| `transformPass()` | 公司转型判定（亏损 + 冷却 + 更优行业 → 概率转型） |
| `tick()` | 主入口，按 1→5 顺序执行 |
| `_G.TT_ECON_MARKET` | 对外暴露：tick / priceFactor / goodsPrice / avgWage / transform |

## 五、跨脚本通信（全局桥）

| 全局变量 | 定义处 | 使用处 |
|---|---|---|
| `_G.TT_ECON_INDICATORS` | indicators.lua 末尾 | economy.lua `computeIndicators()` |
| `_G.TT_ECON_MARKET` | market.lua 末尾 | economy.lua `marketTick()`、`updateCompanyFinance()` |
| `_G.TT_ECON_DECISIONS` | decisions.lua 末尾 | economy.lua `runDecisionModule()` |
| `_G.TT_ECON_HELP` | help.lua | economy.lua 入口菜单 |
| `_G.TT_ECON_COMPAT` | compat.lua | economy.lua 兼容管理、`activeTteeMap()` |
| `_G.TT_ECON_WINDOWS` | economy.lua / help.lua | 可视化绑定统一隐藏窗口 |

## 六、月度运行顺序（`script:nextMonth`）

```
pushHistory()            -- computeIndicators(true)：推进 CPI/PPI，更新全部指标
monthlyTick():
  1  marketTick()        -- ★ market.lua：价格→工资→消费→需求→转型（最先）
  2  syncCompaniesWithZones()   -- 商业扩张 → 新公司
  3  listingTick()              -- 上市
  4  constructionTick()         -- 公司建设
  5  for each co: updateCompanyFinance()  -- 读新价格算盈利；companyDecision() 破产/上市/贷款/融资
  6  bankruptcyDissolutionPass()-- 破产满年解散 + 失业缓冲
  7  runDecisionModule()        -- decisions.lua 内外部决策
  8  acquisitionPass()          -- 收购
  9  bondIssueTick() / updateSecurities() / bondTick()  -- 债券与证券
 10  demandTick()               -- 按新 need 刷新自产比例；缺口催生新公司
 11  realEconomyTick()          -- 净额转入模拟资金池
```

## 七、按功能查找

| 想改… | 去哪 |
|---|---|
| **GDP 规模 / 平减** | economy.lua `computeIndicators()` 采集 + indicators.lua `compute` 第 1 步 |
| **GDP 与收入的分配关系** | indicators.lua `IND_LABOR_SHARE`（劳动报酬份额） |
| **CPI 漂移** | indicators.lua `IND_CPI_K_GAP/SUPPLY/REVERT/GINI_DRAG` |
| **PPI 漂移** | indicators.lua `IND_PPI_K_GDP/SUPPLY/REVERT` |
| 人均/中位/基尼（形状） | economy.lua `estimateResidentIncome()`、`calcResidentWage()`；校准在 indicators.lua 第 4 步 |
| 失业率 / 就业率 | indicators.lua 第 2 步（`IND_UNE_*`） |
| 指标平滑抖动 | indicators.lua `IND_SMOOTH` |
| **货物价格 / 供需定价** | market.lua `updatePrices()`、参数 `PRICE_*` |
| **公司平均工资** | market.lua `updateWages()`；显示在 economy.lua `openCompanyDetail()` 的 KPI |
| **消费系数 / 需求传导** | market.lua `updateConsume()`、`applyDemand()` |
| **公司转型** | market.lua `transformPass()`、参数 `TRANSFORM_*` |
| 公司盈利/景气 | economy.lua `updateCompanyFinance()`、`industryProsperity()` |
| 公司决策（裁员/收购…） | decisions.lua `internalDecision()` / `externalDecision()` |
| 需求自产比例 / 玩家建设影响 | economy.lua `selfRateBonus()`、`refreshDemandSelfRate()`、`scanZones()` |
| 破产解散 / 失业缓冲 | economy.lua `bankruptcyDissolutionPass()`、`currentUnemploymentBuffer()` |
| 证券 / 债券 | economy.lua `updateSecurities()`、`bondIssueTick()`、`bondTick()` |
| 模拟资金池 | economy.lua `realEconomyTick()`、`getStore()` 里的 `simCash` |
| 界面缩放 | economy.lua `wrapScaled()`、`getUiScale()` |
| 游戏内说明文字 | help.lua `HELP_SECTIONS` |
| 入口按钮 / 菜单 | economy.lua `addEconomyButton()` |
| 数据导出 | economy.lua `doExport()`、`saveChatterStore()` |

## 八、四方联动闭环示意图

```
        ┌─────────────── 正反馈 ───────────────┐
        │                                       │
   公司盈利 ↑ ──→ 平均工资 ↑ ──→ 消费系数 ↑ ──→ 需求 ↑
        ↑                                       │
        │                                       ↓
        └──────────── 盈利 ↑ ←──────────── 销量×价格
                                                   ↑
        ┌─────────────── 负反馈 ───────────────┐   │
        │                                       │   │
   玩家建设 ↑ ──→ 自产(供给) ↑ ──→ 价格 ↓ ──────┘   │
        │                                       │
        └────────────── 盈利 ↓ ────────────────┘
约束：失业率高→工资涨不动；CPI 高→消费力↓；价格高→需求↓
```

## 九、指标联动闭环（GDP 为核心）

```
                     产出法（消费 × 消费系数 + 商业 + 工业）
                                   ↓
                            GDP（唯一规模锚）
             ┌─────────────────────┼─────────────────────┐
             ↓                     ↓                     ↓
   劳动报酬池 = GDP×55%      GDP 增速              GDP 增速
             ↓                     ↓                     ↓
        PCI（均值校准）          PPI                 UNE（周期性失业）
        ├→ MED（中位/均值比）                            ↓
        └→ GINI（分布形状）                        收入模型就业判定
             │                                          ↓
             └──────── 人均产出增速 ──→ CPI ←── 基尼抑制
                                          ↓
                                   下月 GDP 平减（负反馈）
```

- **正反馈**：GDP↑ → 收入↑ → 消费系数↑ → 消费项↑ → GDP↑
- **负反馈**：CPI↑ → 平减↑ → GDP↓ ｜ GDP 增速↓ → 失业↑ → 收入分布恶化
- **不变量**：GINI 由阶级结构与就业判定决定，不受金额缩放影响
- **幂等**：只有 `pushHistory()`（月度）传 `advance=true`；打开统计页只读，不推进价格
