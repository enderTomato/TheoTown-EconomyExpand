# 开发字典（economy.lua）

面向后续维护者的速查手册，记录数据结构、包装函数、官方 API 边界与系统联调关系。使用者文档见 `README.md`。

---

## 一、分层结构

| 层 | 位置 | 职责 |
| --- | --- | --- |
| 数据层 | `getStore()` 及 `st.*` | 所有业务数据存于 `City.getStorage()['ttEcon']`，跟随存档 |
| 计算层 | `computeIndicators`、`estimateResidentIncome`、`calcResidentWage`、`ensureDemand`、`updateCompanyFinance` 等 | 只读官方接口 + 模内参数推演 |
| 联调层 | `tr`、`applyCityMoney`、`listRoadPoints`、`scanZones`、`draftId`、`activeTteeMap`、`selfRateBonus`、`refreshDemandSelfRate`、`chatterBand`、`loadChatterStore`、`saveChatterStore`、`refreshChatter` | 跨系统包装，屏蔽 API 差异 |
| 调度层 | `script:nextMonth` → `pushHistory` → `monthlyTick` | 月度总调度，顺序敏感 |
| UI 层 | `createDraggableWindow` + `wrapScaled` + 各 `openXxx` / `buildXxxContent` | 可拖动窗口 + 统一缩放代理 |
| 入口层 | `addEconomyButton`、`TheoTown.registerCommand` | 工具栏按钮与控制台命令 |
| 说明层（独立脚本） | `help.lua` | 查看说明页；`main.json` 的 script draft，经全局桥接调用 |
| 兼容层（独立脚本） | `compat.lua` | TTEE 兼容检测：读取全局共享存储，供 economy.lua 兼容管理页与需求系统使用 |
| 决策层（独立脚本） | `decisions.lua` | 公司内外部经营决策：经 `_G.TT_ECON_DECISIONS.run(st,ctx)` 被月度 tick 调用 |
| 指标层（独立脚本） | `indicators.lua` | 以 GDP 为核心的联动引擎：GDP→PCI/MED/GINI，并带动 PPI/UNE/EMP；经 `_G.TT_ECON_INDICATORS.compute(st,raw,advance)` 被 `computeIndicators` 调用 |
| 市场层（独立脚本） | `market.lua` | 四方联动闭环：货物价格 / 平均工资 / 消费系数 / 需求传导 / 公司转型；经 `_G.TT_ECON_MARKET.tick(st,ctx)` 被月度 tick **最先**调用 |

### 五脚本桥接机制

`main.json` 是六个 script draft 的数组：`$tt_econ_main00 → economy.lua`、`$tt_econ_indicators00 → indicators.lua`、`$tt_econ_market00 → market.lua`、`$tt_econ_compat00 → compat.lua`、`$tt_econ_help00 → help.lua`、`$tt_econ_decisions00 → decisions.lua`。官方机制确认：一个 draft 可挂多个 script，每个 script 实例有独立的 `script` 回调表，Lua 全局变量跨脚本可见。据此：

- **说明桥接**：`help.lua` 顶层定义 `_G.TT_ECON_HELP = { open, sections }`；`economy.lua` 主菜单「? 查看说明」调用 `_G.TT_ECON_HELP.open()`，并做存在性检查（缺 `help.lua` 时给 toast，不崩）。
- **兼容桥接**：`compat.lua` 顶层定义 `_G.TT_ECON_COMPAT = { scan, getCoverFrame, getBuildingInfo, buildDirectionMap, regKey }`；`economy.lua` 的兼容管理页与 `scanZones` 通过它读取登记的 TTEE 兼容模组。
- **决策桥接**：`decisions.lua` 顶层定义 `_G.TT_ECON_DECISIONS = { run, decisionRoll }`；`economy.lua` 的 `runDecisionModule()` 构造 ctx（log/fmt/formatNumber/noise/day/displayName）后调用 `run(st, ctx)`，返回的日志文本由主脚本写入经济日志。决策模块缺载时 `runDecisionModule` 直接跳过。
- **指标桥接**：`indicators.lua` 顶层定义 `_G.TT_ECON_INDICATORS = { compute }`。`economy.lua` 的 `computeIndicators(advance)` 只负责**采集**（人口/岗位/逐建筑营收/消费系数/上期价格），把原始量装进 `raw` 后调用 `compute(st, raw, advance)`；引擎返回 8 项指标与 meta。`raw.incomeFn(une)` 是回调，让引擎把本月失业率回灌收入模型（`estimateResidentIncome(st, une)`）。引擎缺载时 `computeIndicators` 走简化回退（保留 GDP，不做跨指标联动）。
- **市场桥接**：`market.lua` 顶层定义 `_G.TT_ECON_MARKET = { tick, priceFactor, goodsPrice, avgWage, transform }`；`economy.lua` 的 `marketTick()` 构造同一套 ctx 后**最先**调用 `tick(st,ctx)`；`updateCompanyFinance()` 通过 `priceFactor(st,industry)` 读取行业价格因子（缺载回退 1.0）。市场模块自带 `num/clamp/r01`，并将 `ctx.noise` 的 [-1,1] 经 `r01` 转 [0,1] 供概率判定。
- **不共享 local**：`help.lua` / `compat.lua` / `decisions.lua` 各自自带精简工具（num/clamp），不复用 economy.lua 的 local 函数。缩放通过固定 `STORE_KEY='ttEcon'` 从存档读取，与主脚本一致。
- **备用入口**：`help.lua` 自行注册 `help` 控制台命令，不依赖 economy.lua。
- **加载顺序无关**：桥接函数在运行时（点击时/进入城市时/月度 tick）调用，晚于所有脚本加载，因此不依赖 draft 顺序。

---

## 二、存档数据字典（`st = City.getStorage().ttEcon`）

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `month` | number | 已结算月份数 |
| `settings.uiScale` | number | 界面缩放 0.5~1.5，默认 1.0 |
| `settings.visible[key]` | bool | 统计页 8 指标显隐 |
| `settings.listing` | string | `always` / `random` / `operating`（默认） |
| `settings.simMode` | string | 恒为 `sim`（真实模式锁定，切换提示暂未开放；老档 `real` 载入时强制回 `sim`） |
| `settings.construction` | string | `allow` / `deny`（默认） |
| `settings.language` | string | `cn` / `en` / `native`（默认） |
| `settings.listingBatch` | number | 随机上市批次年份，20 年一跳 |
| `settings.workHours` | string | `6` / `8`（默认） / `12` / `custom` |
| `settings.customHours` | number | 自定义工时，<24h、1 位小数，默认 8.0 |
| `settings.workDays` | number | 每周在职天数 `3` / `5`（默认） / `7` |
| `settings.buildingSlots` | number | 单栋商业/办公建筑最多绑定公司数 `1`（默认）~`20`，老档升级时钳制到 1~20 |
| `wageModel` | table | 当期收入模型缓存 `{pci,med,gini,monthlyTotal,samples}`；`gini` 用两两差值法、分母 `(Σw)²` |
| `marketState` | table | 市场闭环状态（market.lua 维护）：`{month, goods={[ci_gi]={price,prev}}, avgWage, consumeIndex}`；按存档隔离 |
| `co.avgWage` | number | 公司平均月薪（market.lua 每月更新，详情页显示） |
| `co.transformCooldownUntil` | number | 公司下次可转型的绝对天数 |
| `demand[ci][key].baseNeed` | number | 货物基准需求（首次记录，need 由 baseNeed×消费×价格弹性派生） |
| `financeReport` | table | 模组月度收支 `{month,resident,dividend,demand,income,expense,net,applied}` |
| `price.cpi / ppi` | number | 价格指数；开局 0，首次有居民置 100 |
| `indicators` | table | 8 项当期指标快照 |
| `history[key]` | array | 各指标按月历史（图表数据源） |
| `companies[]` | array | 公司；`building={x,y,type}`、`subsidiaries[]` 为绑定建筑 |
| `market` | table | 开盘/收盘时间、涨跌停、杠杆、`chatterMode`（`comment` 默认 / `barrage`） |
| `portfolio[coId]` | table | 玩家持仓 `{shares, avgPrice, leverage}` |
| `bonds[bondId]` | table | 公司发行的债券 `{id,coId,issuer,face,coupon,monthsLeft,totalMonths,principal,price,prevPrice,closes,active,issueMonth}`；面值 `BOND_FACE=1000` |
| `bondHoldings[bondId]` | table | 玩家债券持仓 `{qty,avgPrice}` |
| `bondSeq` | number | 债券发行流水号 |
| `co.lossMonths` | number | 连续亏损月数；破产需 ≥6 月且资不抵债 |
| `co.bankruptSince` | number | 进入破产状态的月份；破产满 12 个月且仍有债务触发解散 |
| `co.status` | string | `active`/`bankrupt`/`dissolved`；`dissolved` 公司从 `st.companies` 移除 |
| `co.decisionCooldownUntil` | number | 决策冷却截止的绝对天数（`City.getAbsoluteDay()`，无该 API 时按 `month×30`）；未到期不再决策 |
| `co.crashFlag` | number or nil | 崩跌发生的月份（=st.month），供列表「崩」角标显示 |
| `co.prevEquity` | number | 上月净资产，用于净资产骤降检测 |
| `co.bondCooldown` | bool | 发债冷却标记，每月调度末清除 |
| `unemploymentBuffer[]` | array | 待业缓冲条目 `{count, untilMonth}`；公司解散时原员工进入 12~24 个月缓冲，计入失业率 |
| `dissolvedCompanies[id]` | string | 已解散公司 `id→名称` 映射，供命名去重 |
| `chatter[coId]` | array | 言论显示缓存 `{ {text,band}, ... }`；兼容旧字符串数组 |
| 全局 `ttEconChatterJson` | JSON string | 独立言论文件槽（全局、跨存档）：`{format,version,mode,rules}` |
| `demand[ci][key]` | table | 货物 `{need,hold,pro,imp,baseRate}`；`baseRate` 为分区加成前的自产率 |
| `events[]` | array | 经济日志（最新在前，上限 `MAX_EVENTS`） |
| `simCash` | number | 模拟资金池：首次注入启动资金 ¤100000（`simCashSeeded` 标记仅一次）；买入扣款、卖出回款、月度净额共用此池，供公司详情页融资消耗；不触碰游戏真实金钱 |
| `pendingCredit` | number | 历史遗留字段：真实模式锁定后 `applyCityMoney` 已无调用点，此字段不再变化，仅为兼容旧存档保留 |
| `compatEnabled[modId]` | bool | TTEE 兼容模组开关（缺省=启用），按存档隔离；仅控制该模组 TTEE 建筑在需求系统的自产加成 |
| 全局 `ttEconCompat` | table | 全游戏共享存储 `TheoTown.getFileStorage()` 下的键，兼容模组注册脚本写入的登记表；由 `compat.lua` 消费 |

---

## 三、包装函数字典

| 函数 | 签名 | 作用与注意 |
| --- | --- | --- |
| `num(v)` | `number` | 把 nil/NaN/非数字安全转为 0，所有算术入口都过它 |
| `clamp(v,lo,hi)` | `number` | 区间约束；已提前到文件顶部，避免前向引用 |
| `fmtValue(key,v)` | `string` | 按指标类型格式化（货币/百分比/小数），图表纵轴刻度复用 |
| `tr(text)` | `string` | 语言包装：`en` 查词典，`native` 走 `TheoTown.translateInline`，否则原文 |
| `applyCityMoney(delta)` | `delta, applied` | **已无调用点**（真实模式锁定后 `realEconomyTick` 直接写 `simCash`），仅保留兼容旧档。原逻辑：亏损走 `City.spendMoney`、盈利尝试 `City.earnMoney` 并校验存入 `pendingCredit`。个股买卖从不走此函数 |
| `openFinanceDialog(co, onDone)` | `void` | 公司融资对话框：输入金额 ≤ `simCash` 时扣池、注资公司净资产、按股价折算玩家股份、更新股东结构、写日志；刷新详情页 |
| `readMoney()`（详情页内） | `number or nil` | 封装 `City.getMoney` + pcall；缺失返回 nil（当前买卖不用，保留兼容） |
| `moneyText(v)`（详情页内） | `string` | 金额格式化为带千分位的整数文本，供金额画布与 toast 复用 |
| `listRoadPoints()` | `array` | 封装 `City.countRoads/getRoad`，返回 `{x,y,level}`，全部 pcall 保护 |
| `scanZones()` | `table` | 扫描商业/工业/农业建筑数量与 draft（`{com,ind,agr,comDraft,indDraft,agrDraft,ttee}`）；农业区以 draft id 含 `farm/agri/ranch` 识别；`ttee[dir]=Σ(宽×高×(等级+1))` 仅统计已启用兼容模组的建筑 |
| `draftId(d)` | `string or nil` | 取建筑 draft id，兼容 `.id` 属性与 `:getId()` 方法 |
| `activeTteeMap()` | `table` | 由 `_G.TT_ECON_COMPAT.scan` + `st.compatEnabled` 过滤出启用模组的 `建筑id→方向` 映射 |
| `selfRateBonus(gname,zones)` | `number` | 分区 + TTEE 兼容建筑 → 货物自产加成；分区上限 0.6、叠加 TTEE 后总上限 0.95；方向→货物见 `TTEE_DIR_GOODS` |
| `refreshDemandSelfRate(st)` | `void` | 每月按最新分区重算 `pro/imp`，保留 `baseRate` 不被覆盖 |
| `listBindableBuildings()` | `array` | 可绑定公司的商业/工业建筑坐标 |
| `pickFreeBuilding(st)` | `building or nil` | 统计各建筑已绑定数，返回绑定数 < `st.settings.buildingSlots`（1~20）的建筑；无可选则 nil |
| `wrapScaled(real,scale)` | `proxy` | 递归缩放所有 `addXxx` 的 x/y/width/height；回调 self 仍是真实对象 |
| `createDraggableWindow(args)` | `{window,content,close,onClose}` | Mac 风格可拖动窗口；`content` 为缩放代理 |
| `addSettingRow(c,y,label,opts,get,set,beforeSet?)` | `void` | 设置页互斥按钮行，统一 `isPressed` 判定；`beforeSet(v)` 返回 false 可拦截（真实模式按钮用它弹"暂未开放"） |
| `_G.TT_ECON_COMPAT.scan()` | `array` | compat.lua 提供；读共享存储 `ttEconCompat`，返回规整列表 `{id,title,text,author,version,coverDraftId,buildings[]}`，按 id 排序 |
| `_G.TT_ECON_COMPAT.getCoverFrame(id)` | `frame or nil` | 取建筑 draft 预览帧作封面（预览帧→普通帧→draft 本身回退） |
| `_G.TT_ECON_COMPAT.getBuildingInfo(id,fallback)` | `{w,h,level}` | 取建筑尺寸/等级，读不到回退注册值 |
| `_G.TT_ECON_COMPAT.buildDirectionMap(mods)` | `table` | 构建 `建筑id→TTEE方向` 映射 |
| `bondIssueTick(st,month)` | `void` | 稳健上市公司按噪声概率发债，募资注入净资产、增加负债，设冷却 |
| `bondTick(st,month)` | `void` | 债券信用定价 + 每月付息给持仓玩家 + 到期按面值兑付，均走 `simCash` |
| `bondPriceText(b)` | `price,chg` | 债券现价与相对上月涨跌，供列表显示 |
| `jsonEncode(v,seen,depth)` | `string` | 带循环引用保护的 JSON 序列化（导出与言论槽共用，已提前到 0b 节） |
| `jsonDecode(s)` | `value or nil` | 轻量递归下降 JSON 解析；失败返回 nil，调用方回退默认 |
| `chatterBand(chg)` | `rally/up/flat/down/crash` | 涨跌幅 → 言论档位；≥+5 大涨、>−0.5 平盘、≤−5 大跌 |
| `loadChatterStore()` | `{mode,rules}` | 读全局 JSON 槽；缺失/损坏时回退内置库与存档模式 |
| `saveChatterStore(data)` | `string` | 写全局 JSON 槽并返回 JSON 文本（可复制另存为文件） |
| `refreshChatter(co)` | `array` | 按当前涨跌生成 6 条 `{text,band}` 写入 `st.chatter` 缓存 |
| `currentWorkHours(st)` | `number` | 读工时设置；custom 限 0.1~23.9h、1 位小数 |
| `currentWorkDays(st)` | `number` | 读每周在职天数 3/5/7 |
| `calcResidentWage(class,co,base,hours,days,seed)` | `number` | 阶级定上限、公司盈利率定下限，叠加教育/行业系数与 0.95~1.20 波动；`r=noise01(seed,83)` 保证工资落在 `[floor,cap]`，不再被截成 0 |
| `estimateResidentIncome(st,uneOverride)` | `table` | 分层抽样算收入**形状**（3×24=72 个固定样本）。年化基准=岗位工资当量+`getIncome()` 正向补充+人均 0.5 保障；就业比例优先取 `uneOverride`（本月引擎值），其次上月 `UNE`，再回退岗位/劳动力比；中位数在累计权重 50% 处线性插值；返回 `{pci,med,gini,monthlyTotal,rawPci,rawMed,samples}`，`rawPci/rawMed` 是未放大的形状值供引擎校准 |
| `noise01(x,y)` | `number` | 把官方 `City.noise` 的 `[-1,1]` 映射为 `[0,1]`：`(noise+1)/2`。收入/就业模型必用；其他模块（股票/公司/需求/债券）仍直接用原始 noise，属同类隐患 |
| `openBuildingPicker(co,onPicked)` | `void` | **可视化改绑**：用 `setTreeVisible` 递归隐藏全部窗口（`_G.TT_ECON_WINDOWS` 注册表，含子 textField/label）→ 露出地图 → `script:earlyTap/clickAny` 点选建筑 → 二次确认 → 写回 `co.building` 并递归恢复窗口。非绑定态不拦截地图点击 |
| `setTreeVisible(node,v)` | `void` | 递归对 GUI 子树每个节点显式 `setVisible(v)`（`countChildren/getChild`），`pcall` 保护。因官方 `setVisible` 只作用于单个对象，父 panel 隐藏后子 textField 仍穿透显示，必须逐节点设置。进入/退出绑定、确认框切 HUD 显隐都走此函数 |
| `currentUnemploymentBuffer(st)` | `number` | 统计 `st.unemploymentBuffer` 中未过期（`(untilMonth>month)`）的缓冲人数，就地清除过期条目；并入失业率分子 |
| `bankruptcyDissolutionPass(st)` | `void` | 破产满 12 月且仍有债务 → 解散：记日志、清建筑、`status='dissolved'`、员工进失业缓冲、公司名入 `dissolvedCompanies` |
| `runDecisionModule(st)` | `void` | 构造 ctx 调用 `_G.TT_ECON_DECISIONS.run(st,ctx)`，把返回的决策日志文本写入经济日志；模块缺载则跳过 |
| `computeIndicators(advance)` | `table` | 采集原始量 → 调 `_G.TT_ECON_INDICATORS.compute` → 写 `st.price`/`st.indicators`。`advance=true` 才推进 CPI/PPI（仅 `pushHistory` 月度调用），打开统计页传 false 不漂移 |
| `marketTick(st)` | `void` | 构造 ctx 调用 `_G.TT_ECON_MARKET.tick(st,ctx)`（价格/工资/消费/需求/转型），在月度 tick 最先执行；模块缺载则跳过 |
| `market.updatePrices(st,ms)` | `void` | 供需比=供给(自产+进口)/需求 → 目标价格 → 平滑收敛；供过于求价格跌 |
| `market.updateWages(st,ms)` | `void` | 公司平均工资=人均收入×行业系数×盈利拉动×失业压制，写 `co.avgWage`，汇总全城均薪 |
| `market.updateConsume(st,ms)` | `void` | 消费系数 = 均薪/基准 ×(1−CPI侵蚀)，限幅 0.5~1.6 |
| `market.applyDemand(st,ms)` | `void` | need = baseNeed × 消费系数 × 价格弹性 |
| `market.transformPass(st,ms,ctx)` | `table` | 亏损+冷却到期+异类别更优行业 → 概率转型，扣重组成本、写冷却、返回日志 |
| `market.priceFactor(st,industry)` | `number` | 行业类别均价乘子（0.45~1.6），供 economy 盈利计算 |
| `scanBuildingEconomy(st)` | `void` | 遍历全城商业/工业建筑，按 `getPerformance/getLevel/大小/getTax` 估算月营收写 `building:getStorage().lastRevenue`；GDP 与公司财务共用 |
| `logEvent(st,text)` | `void` | 写经济日志，最新在前 |

---

## 四、官方 API 边界（已核实）

### 可用
- `City.getPeople(level)` / `getCommercialJobs(level)` / `getIndustrialJobs(level)` / `getIncome()` / `noise(x,y)` / `getAbsoluteDay()`（返回游戏绝对天数，决策冷却期用；缺失时按 `month×30` 回退）
- `City.countBuildings()` / `getBuilding(i)`；`Tile.getBuildingDraft(x,y)` + `draft:isCommercial()/isIndustrial()`
- **建筑级只读接口（逐建筑营收估算用）**：`Tile.getBuilding(x,y)` → building 对象；`building:getPerformance()`（float，1.0=100% 运营绩效）、`building:getStorage()`（建筑级持久表，写入 `lastRevenue`/`lastRevenuePerf`）；`draft:getLevel()`（0~2 财富等级）、`draft:getWidth()/getHeight()`；`City.getTax(rci, level)`（税率%，rci 取 `City.TAX_COMMERCIAL/TAX_INDUSTRIAL/TAX_RESIDENTIAL`，level 1~3）
- `City.countRoads()` / `getRoad(i)` → `x, y, level`
- `City.getStorage()`（存档级）、`TheoTown.getFileStorage()`（全局持久；用作 `ttEconChatterJson` 独立言论槽与导出兜底槽）
- `City.spendMoney(amount)`（扣款，模组已无调用点）、`City.earnMoney(amount, x, y, showOverlay, budgetItem)`（加款，需特权，已不再尝试）、`City.getMoney()`
- `Builder.buildBuilding(draft,x,y)` / `isBuildingBuildable(draft,x,y,checkZone,checkRoad)`（沿路检查，公司建设用）
- `TheoTown.translateInline(str)` / `registerCommand(name,fn)` / `postpone(fn,delayMS)`
- `GUI.createMenu` 与 `addButton/addCanvas/addLabel/addLayout/addListBox/addPanel/addSlider/addTextField/addIcon/addTextFrame`
- **可视化选建筑用**：`gui:setVisible(state)` / `gui:isVisible()`（窗口显隐，隐藏全部窗口后露出地图）；`gui:countChildren()` / `gui:getChild(i)`（遍历 GUI 子树，`setTreeVisible` 递归逐节点 setVisible，解决父 panel 隐藏后子 textField 穿透显示的问题）；`gui:delete()`（HUD 关闭走 `close()`→`delete()` 并从注册表注销）；`script:earlyTap(tileX,tileY,x,y)`（工具处理前拦截地图点击，返回 false 阻止默认工具与建筑详情弹窗）；`script:clickAny(tileX,tileY)`（工具未处理时的兜底点击，返回 false 阻止后续 dialog）；`Tile.getBuildingXY(x,y)`（取建筑锚点坐标，使改绑坐标与列表选择器一致）
- `Drawing.drawRect/drawLine/drawCircle/drawText/setClipping/resetClipping/reset`
- 生命周期：`script:init/enterCity/buildCityGUI/nextMonth`，及地图交互 `script:earlyTap/clickAny`

### 不存在或不可用
- **官方无「分行业收入 / 单建筑收入」API**：`City.getIncome()` 只返回全市月度总收入（不按工商分类），`City.getMoney()` 为全市资产；Building 模块无 income/revenue/profit 字段。逐建筑营收只能基于 `getPerformance`/`getLevel`/`getTax`/建筑大小做模内估算（见 `scanBuildingEconomy`）。
- `Script.registerEvent`、`onDrawUI`、`onTouch`（拖动改用 `onUpdate` + `getTouchPoint()`）
- **直接加钱 API 均不可用**：`spendMoney(负数)` 被封堵；`City.earnMoney(...)` 属特权 API，普通账号调用被静默拦截。因此个股买卖与被动盈亏全部改为**纯模拟**（`st.simCash`），完全不依赖任何加钱 API；真实模式已锁定，`applyCityMoney` 和 `pendingCredit` 均为死代码，仅保留兼容旧存档。
- 已回滚「月收入凭证」方案（曾预置 4 个 `require privileges` 隐藏建筑 draft），恢复为零特权的纯模拟资金池；`main.json` 含六个 script draft（economy / indicators / market / compat / help / decisions）。
- 官方没有「自动贴路放建筑」API，`isBuildingBuildable(...,true,true)` 只做条件检查；公司建设自行遍历道路点 + 邻格候选
- 官方没有容器级递归缩放 API，故用 `wrapScaled` 代理

---

## 五、系统联调关系

```
City.*（只读官方数据）
        │
        ├─→ computeIndicators(advance) ─→ _G.TT_ECON_INDICATORS.compute（GDP 为核心）
        │        └─→ st.indicators / st.price ──→ pushHistory ──→ st.history ──→ 统计图表
        │                                                              ↑
        │                                                   纵轴 = 当前显示指标最大值
        ├─→ estimateResidentIncome ──→ st.wageModel ──→ PCI/MED/GINI
        │        ↑ 阶级/教育/行业/就业状态/公司盈利 + 工时/天数
        │        ├─→ CPI 需求压力（消费能力=(MED+PCI)/2，基尼抑制）← 消费侧与收入侧同口径
        │        └─→ realEconomyTick ──→ st.financeReport ──→ 经济日志页「模组月度收支」
        ├─→ ensureDemand ──→ st.demand ──┬─→ canCreateCompany（三条件）
        │        ↑                       ├─→ industryProsperity ──→ 公司财务
        │        │                       └─→ realEconomyTick ──→ st.simCash（模拟资金池，不碰局内金钱）
        │   scanZones / selfRateBonus（分区 + TTEE 兼容建筑 → 自产比例）
        │
        ├─→ scanZones ──→ 建筑 draft ──→ constructionTick ──→ 子公司绑定
        │
        └─→ compat.lua ──→ TT_ECON_COMPAT.scan ──→ activeTteeMap ──→ scanZones.ttee
                 （共享存储 ttEconCompat，由第三方注册脚本写入；受 st.compatEnabled 开关控制）

证券言论流（打开个股详情页时触发）：
  ensureSecurities → changePct → chatterBand → loadChatterStore(rules)
        → refreshChatter → st.chatter 缓存 → 评论式 ListBox / 弹幕式 Canvas(onUpdate)
  切换模式：交易设置 setChatterMode → st.market.chatterMode + saveChatterStore
  导出：econ_chatter / 导出页按钮 → saveChatterStore(loadChatterStore())

monthlyTick 顺序（勿随意调整）：
  marketTick（★独立 market.lua：价格→工资→消费→需求→转型，必须最先）
  → syncCompaniesWithZones → listingTick → constructionTick
  → 公司财务/updateCompanyFinance（读 market 最新价格算盈利）+ companyDecision
  → bankruptcyDissolutionPass（破产满一年解散 → 员工进失业缓冲）
  → runDecisionModule（独立 decisions.lua：内外部决策 + 随机偏移 + 冷却期）
  → acquisitionPass（收购）→ bondIssueTick（发债）
  → updateSecurities（含崩跌判定）→ bondTick（债券定价/付息/兑付）
  → demandTick（按 market 更新后的 need 刷新自产率）→ realEconomyTick（净额转入 simCash）→ 日志

失业率链路：公司解散/决策裁员 → st.unemploymentBuffer
  → currentUnemploymentBuffer()（统计未过期缓冲人数）
  → computeIndicators：GDP→UNE（含缓冲人数）→收入形状→PCI/MED→CPI/PPI（indicators.lua）
```

说明：`enterCity` 中必须先 `ensureDemand()` 再 `ensureCompanies()`，否则公司三条件读不到市场需求。

---

## 六、扩展指南

- **新增指标**：在 `METRICS` 加一项 → `computeIndicators` 产出同 key → `getStore` 自动补 `history[key]` 与 `visible[key]`；图表与纵轴自动适配。
- **新增货物**：在 `GOODS_CATEGORIES` 加 `goods` 项即可，`ensureDemand` 与进度条自动生成；若要分区加成，在 `selfRateBonus` 里加分支。
- **新增设置项**：`getStore().settings` 加默认值 + 老存档升级 → `addSettingRow` 加一行 → 在对应 tick 中读取。
- **新增页面**：复用 `createDraggableWindow`，用 `buildXxxContent(c,dlg)` 构建内容；需要集成导航时追加到 `SETTINGS_TABS` 与 `SETTINGS_BUILDERS`。
- **新增兼容模组**：照 `ttee_register.lua.example` 写注册脚本（填 `id/title/text/author/version/coverDraftId/buildings[{id,ttee,w,h,level}]`），挂到该模组的 `main.json` script draft；数据写入 `TheoTown.getFileStorage().ttEconCompat[modId]`。方向值须在 `compat.lua` 的 `DIRECTIONS` 白名单内，并在 `economy.lua` 的 `TTEE_DIR_GOODS` 配好受影响货物，重启游戏后出现在兼容管理页。
- **改言论库**：编辑 `DEFAULT_RULES` 的五个档位，或外部修改 `ttEconChatterJson` 的 `rules` 后由 `loadChatterStore` 读取；新增档位需同步 `CHATTER_COLORS` 与 `chatterBand`。
- **调 GDP 与分配关系**：`indicators.lua` 的 `IND_LABOR_SHARE=0.55`（劳动报酬占 GDP 份额）决定 PCI 水平——调大则人均收入高、消费旺、CPI 压力大；`IND_GDP_CASH_RATE=0.003` 决定居民收入转入模拟资金池的比例。`economy.lua` 的 `GDP_SCALE=INCOME_SCALE=220` 把产出放大到与收入同量纲，二者必须相等，否则 `PCI = GDP×份额÷人口` 恒等式断裂。
- **调收入模型**：`CLASS_WAGE_CAP`（阶级上限）、`EDU_WAGE_FACTOR`（教育）、`INDUSTRY_WAGE_FACTOR`（行业）、`BASE_MIN_FACTOR`（盈利下限基准）四个表即可；就业状态比例在 `estimateResidentIncome` 的 `empRate` 与 0.12 休息阈值处调整。
- **调公司盈亏/破产**：`updateCompanyFinance` 的 `targetProfit = clamp(5 + (prosperity-NEUTRAL)*40, -10, 20)` 决定利润率均值（越低越易亏）；收敛速率 0.25。破产阈值在 `companyDecision`：`lossMonths>=6 且 equity<0` 或 `>=3 且严重资不抵债`。崩跌触发在 `updateSecurities`（净资产骤降 25% / 连续亏损缩水 40% / 资不抵债），跌幅 `crashDepth=12~30`。
- **调基尼系数**：在 `estimateResidentIncome` 的两两差值法处，分母 `sumWSq = (Σw)²` 不可改为 `Σw`（会恒为 1）；样本层级 `N=24`、各阶级工资区间见 `calcResidentWage`。抖动由 `indicators.lua` 的 `IND_SMOOTH=0.28` 平滑。公式与坑位详见 `GDP计算代码.md`。
- **调 CPI/PPI（indicators.lua）**：参数全在 `indicators.lua` 顶部 `IND_*` 区，`economy.lua` 里的 `CPI_*`/`PPI_*` 已标记弃用仅为兼容。`IND_CPI_K_GAP=0.60`（人均实物产出增速→需求压力）、`IND_CPI_G=0.05`（增速截断）、`IND_CPI_K_SUPPLY=0.0005`、`IND_CPI_K_REVERT=0.010`（**均值回归，务必保留**，否则指数会单向撞边界）、`IND_CPI_GINI_DRAG=0.30`；`IND_PPI_K_GDP=0.50`（实物产出增速，**不要改成 GDP 增速**）、`IND_PPI_G=0.10`、`IND_PPI_K_SUPPLY=0.002`、`IND_PPI_K_REVERT=0.010`。**不要**给 PPI 加 CPI 项——价格传导方向是 PPI→CPI，反向会形成长期通缩拖累。GDP 平减用上月 CPI（滞后一月防同月自指）。**关键**：CPI/PPI/UNE 都用 `output`（未平减实物流量）增速驱动。若改用 GDP 增速，会与平减自指、互相抵消（实测岗位 +55% 时 CPI 纹丝不动）。隔离测试：人均产出 +0.3%/月，30 个月 CPI 99.94→104.39；稳态 CPI 97~105、PPI 86~106，不撞 40/400。
- **调市场闭环（market.lua）**：顶部常量区集中所有系数——`PRICE_SUPPLY_K`（供给过剩压价强度）、`PRICE_SMOOTH/MIN/MAX`、`WAGE_SMOOTH/BASE_FALLBACK/PROFIT_K/UNE_K`（工资）、`CONSUME_MIN/MAX/CPI_K`（消费）、`DEMAND_PRICE_K`（价格弹性）、`TRANSFORM_LOSS_THRESHOLD/SCORE_MARGIN/COOLDOWN_MIN/MAX/COST_RATE`（转型）。调价格敏感度改 `PRICE_SUPPLY_K`；调工资黏性改 `WAGE_SMOOTH`；禁止去掉 `revTrend` 里的 `(priceF-1)` 项或 `applyDemand` 的价格弹性——它们是闭环的负反馈，移除会导致价格/工资单向发散。
- **调公司转型**：`market.lua` 的 `transformPass()`；触发看 `TRANSFORM_LOSS_THRESHOLD`（默认 -3%）；概率 `p=0.25+亏深×0.45`；只在不同需求类别间转（`IND_CAT` 相同则跳过）；成本 `TRANSFORM_COST_RATE=0.08`（净资产 8%，过半转债务）；冷却 360~1080 天。想让转型更积极：降 `TRANSFORM_SCORE_MARGIN`、提高基础概率。
- **调破产解散/失业缓冲**：`bankruptcyDissolutionPass` 的解散门槛 `now - bankruptSince >= 12`（月）、缓冲时长 `12 + floor(noise×13)`（12~24 月）；缓冲人数在 `computeIndicators` 并入失业率。想让失业不影响就业率，去掉该处 `labor += buffered` 的调整。
- **调公司决策**：`decisions.lua` 顶部 `COOLDOWN_MIN_DAYS=30` / `COOLDOWN_MAX_DAYS=1095` 控冷却；`fitness(co)` 为候选适配分（净资产×0.001 + 盈利率×50 + 营收×0.0005 + 员工×0.2）；`decisionRoll` 的 `0.4` 为随机偏移幅度（占基础分比例，越大越容易"选错"）。各类决策的触发阈值在 `internalDecision` / `externalDecision` 内。
- **调绑定数**：`getStore().settings.buildingSlots`（默认 1，钳制 1~20），设置页四档 1/5/10/20；`pickFreeBuilding` 据此筛选，`openEditCompany`/可视化确认页也校验上限。
- **调债券**：`BOND_FACE`（面值，文件顶部）、`bondIssueTick` 的发债概率 0.08 / 票息 3~8% / 期限 12~36 月、`bondTick` 的信用定价 drift 与付息公式。
- **改坐标**：UI 层坐标均为未缩放的 772×510 基准，由 `wrapScaled` 统一缩放，不要手动乘比例。
- **闭包陷阱**：`openStockDetail` 的 `kZoom`、`tfQty`、`leverage` 等必须在定义其闭包**之前**声明，否则 Lua 会解析为全局 nil，导致函数中断、后续控件全部消失（曾引发个股详情页整页空白）。
- **单函数 200 local 上限（luaj 启动崩溃）**：Lua 5.1/luaj 规定每个函数（含主 chunk）最多 200 个局部变量，`local function` 与 for 变量也计入，超限会在加载时报 `Plugin Error ... function at line X has more than 200 local variables`，整个模组无法启动。`economy.lua` 曾有 168 个顶层 local（`local function` 居多），叠加后触发此错。修复：把 34 个纯常量表（如 `METRICS`/`CONSUME_BY_LEVEL`/`BUILDING_REV_*`/`DEFAULT_RULES` 等）改为**全局**（去掉 `local`），顶层 local 降到 135。新增顶层 `local function`/大常量时务必留意此上限，超限就改全局或收进 table。其它脚本（help/compat/decisions）用同名 local 遮蔽全局，互不冲突。

---

## 七、已知限制

- 沙箱无 TheoTown 本体，验证依赖 Lua mock；真机行为以实机为准。
- TTEE 兼容检测受官方 API 限制：无法运行时读其他模组 `plugin.manifest`、也无法读建筑 draft 顶层自定义字段，故采用注册脚本写入共享存储 `ttEconCompat` 的方案；封面用建筑 draft 预览帧代替 manifest 缩略图。兼容模组须先于本模组安装并**重启游戏**，登记信息才会被 `compat.lua` 读到；运行中动态安装的兼容模组需重启才出现。
- 个股买卖为**纯模拟**：首次进入注入启动资金 ¤100000（`st.simCashSeeded` 保证仅一次）；买入按 `价格×数量×杠杆` 从 `simCash` 扣款，余额不足时拦截；卖出回款全额计入 `simCash`。用户可在公司详情页用 `simCash` 融资：扣池、注资公司净资产、按股价折算股份并更新股东结构。资金不足时拒绝成交。
- 个股买卖**完全不依赖加钱 API、不需要账号特权**，也不受「经济模拟」开关约束；该开关只管公司月度盈亏、居民收入、需求依赖等被动结算。杠杆倍率同时放大金额栏、模拟回款与持仓盈亏，为模内约定，非官方 margin 交易。
- 公司建设需要地图已有同类建筑 draft 作为模板；无模板或无道路则该月跳过。每月最多建设一处。
- 农业区通过 draft id 关键词识别，非标准 id 的农业建筑可能归入工业区。
- EN 词典为渐进式，未收录词条保留中文。
- 建筑拆除后已绑定的坐标保留，下次枚举不会主动清理（最终一致性）。
- 股民言论的独立 JSON 槽是全局共享、跨存档的；`st.market.chatterMode` 才随存档隔离。官方无原生写文件 API，JSON 只能经控制台/导出页复制另存，不能由 Lua 直接落盘为文件。
- 弹幕 `onUpdate` 以逻辑像素/帧推进，实际速度随设备帧率变化；`onDraw` 用 `rw/BARRAGE_W` 换算缩放。
- 查看说明是独立脚本：`help.lua` 必须与 `economy.lua` 一同安装。若只装了 `economy.lua`，主菜单「? 查看说明」会提示模块未加载，其余功能完全不受影响。`help.lua` 通过全局变量与主脚本通信，两者不可各自改名 `STORE_KEY`（需同为 `ttEcon`）否则缩放口径不一致。
- 收入模型为模内抽样推演：官方只提供阶级岗位数 `getPeople/getCommercialJobs/getIndustrialJobs(level)` 与 `getIncome()`，没有逐居民的教育/行业/就业状态明细，故这些维度按人口比例分层抽样。**年化基准已改为「岗位工资当量 + `getIncome()` 正向补充 + 人均 0.5 保障」**：因为 `getIncome()` 在发展中城市可能为负/0，旧算法 `max(0,income)×12/pop` 会让基准归零、PCI/MED/GINI 常年为 0。全模组 `City.noise` 值域是 `[-1,1]`（非 `[0,1]`），收入模型统一经 `noise01` 映射；`INCOME_SCALE=220` 把个位数模型值放大到 Theons 显示量纲，`INCOME_TO_CASH` 折算回资金池原速。
- **逐建筑营收是估算，不是官方金额**：`scanBuildingEconomy()` 每月遍历商业/工业建筑，用 `getPerformance`（真实绩效）、`getLevel`（等级）、建筑大小、`getTax`（税率）推算 `lastRevenue` 写入建筑存储。GDP 以 `BUILDING_BLEND=0.6` 混入该营收；`updateCompanyFinance` 以 15% 权重把公司营收锚定到绑定建筑的该营收。系数与公式见 `GDP计算代码.md`，改权重/系数即可调平衡。
- 真实模式已锁定不可切换；居民收入等被动结算的净额转入模拟资金池（`simCash`），数值随城市规模增长。个股买卖（主动交易）为纯模拟，与被动结算共用同一个 `simCash`：买入扣款、卖出回款。
- 债券市场同样走 `simCash`：发债概率与价格纯模内推演，官方无债券 API；债券无信用评级机构、无做市商，价格由发行公司净资产/盈利率/票息推算。玩家持债券的付息与到期兑付由公司净资产承担（净资产不足时仍兑付，模内约定，不触发公司破产）。
- 崩跌与破产均为模内规则：崩跌概率由净资产变化与连续亏损月数确定性触发（非随机事件），破产需持续恶化；两者不影响游戏本身金钱与人口。
- 破产解散与失业缓冲均为模内规则：解散需破产满 12 月且仍有债务；缓冲人数只影响统计指标（失业率/就业率），不产生真实游戏效果，到期自动清除。
- 公司决策模块（`decisions.lua`）为独立 script draft，缺载时 `runDecisionModule` 安全跳过（不影响其它功能）；决策全部为模内推演，冷却期依赖 `City.getAbsoluteDay()`，缺失则按 `month×30` 回退，故真机上冷却精度取决于该 API。随机偏移只为模拟"决策可能出错"，不代表任何真实商业智能。
- `script:earlyTap/clickAny` 对全局 script 的触发以真机为准；可视化改绑已做 `clickAny` 兜底，若点选无反应需实机复核这两个回调。
