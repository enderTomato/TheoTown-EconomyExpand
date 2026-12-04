--[[
  城市经济系统扩展模组 —— 查看说明（独立脚本）
  ---------------------------------------------------------------------------
  本文件是 main.json 中第二个 script draft，与 economy.lua 并列加载。
  官方机制：一个 draft 可挂多个 script；每个 script 实例有独立的 script 回调表；
  Lua 全局变量跨脚本可见，故用 _G.TT_ECON_HELP.open 作为主菜单桥接入口。

  本页纯静态阅读，自带精简工具（clamp / 存档缩放 / 可拖动窗口），
  不复用 economy.lua 的 local 函数（local 不跨脚本共享）。
  存档 uiScale 通过固定 STORE_KEY 读取，与主脚本的界面设置保持一致。
]]

local STORE_KEY = 'ttEcon'
local UI_SCALE_MIN, UI_SCALE_MAX = 0.5, 1.5
local WIN_TITLE_H = 36

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- 从当前存档读取统一缩放（与 economy.lua 的 getUiScale 同口径）
local function getUiScale()
  local bank = City.getStorage and City.getStorage() or {}
  local st = bank[STORE_KEY] or {}
  local s = tonumber(((st.settings or {}).uiScale)) or 1.0
  return clamp(s, UI_SCALE_MIN, UI_SCALE_MAX)
end

-- 递归缩放代理：所有 addXxx 的 x/y/width/height 乘以 scale
local ADD_METHODS = {
  addPanel=true, addCanvas=true, addButton=true, addLabel=true,
  addListBox=true, addSlider=true, addTextField=true, addIcon=true,
  addLayout=true, addTextFrame=true,
}
local function wrapScaled(real, scale)
  if not real then return real end
  return setmetatable({}, {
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

-- Mac 风格可拖动窗口（精简版，逻辑与 economy.lua 一致）
local function createDraggableWindow(args)
  args = args or {}
  local scale = getUiScale()
  local w = math.floor((args.width or 772) * scale)
  local h = math.floor((args.height or 510) * scale)
  local th = math.floor(WIN_TITLE_H * scale)
  local title = args.title or ''
  local root = GUI.getRoot()
  local sw = root.getWidth and root:getWidth() or 1024
  local sh = root.getHeight and root:getHeight() or 576
  local px = math.floor((sw - w) / 2)
  local py = math.floor((sh - (h + th)) / 2)
  if px < 8 then px = 8 end
  if py < 8 then py = 8 end

  local win = root:addPanel{ x=px, y=py, width=w, height=h + th }
  local content = win:addPanel{ x=0, y=th, width=w, height=h }
  local obj = { window=win, content=wrapScaled(content, scale), onClose=args.onClose }
  _G.TT_ECON_WINDOWS = _G.TT_ECON_WINDOWS or {}
  _G.TT_ECON_WINDOWS[obj] = win   -- 登记：可视化绑定时统一隐藏
  local closed = false
  local function doClose()
    if closed then return end
    closed = true
    _G.TT_ECON_WINDOWS[obj] = nil -- 注销
    if obj.onClose then obj.onClose() end
    if win:isValid() then win:delete() end
  end
  obj.close = doClose

  win:addCanvas{
    x=0, y=0, width=w, height=th,
    onDraw = function(self, x, y, cw, ch)
      Drawing.setClipping(x, y, cw, ch)
      Drawing.setColor(38, 44, 56); Drawing.drawRect(x, y, cw, ch)
      Drawing.setColor(72, 82, 98); Drawing.drawRect(x, y + ch - 1, cw, 1)
      local cy = y + ch / 2
      local d = 12 * scale
      local gap = 20 * scale
      Drawing.setColor(237, 106, 94)  Drawing.drawCircle(x+16*scale, cy-d/2, d, d, 1)
      Drawing.setColor(245, 191, 79)  Drawing.drawCircle(x+16*scale+gap, cy-d/2, d, d, 1)
      Drawing.setColor(102, 194, 102) Drawing.drawCircle(x+16*scale+gap*2, cy-d/2, d, d, 1)
      Drawing.setColor(235, 235, 235); Drawing.drawText(title, x + 80 * scale, cy - d/2)
      Drawing.resetClipping(); Drawing.reset()
    end,
    onUpdate = function(self)
      local tx, ty, fx, fy, sx, sy, time = self:getTouchPoint()
      if not time then return end
      px = px + sx; py = py + sy
      if px < 0 then px = 0 end
      if py < 0 then py = 0 end
      win:setPosition(px, py)
    end,
  }
  win:addButton{
    x=10*scale, y=(th-12*scale)/2, width=12*scale, height=12*scale,
    text='', onClick=doClose,
  }
  return obj
end

--------------------------------------------------------------------------------
-- 说明内容：集中定义，供导航标签逐页渲染
--   items 每项 = { 类型, 文本 }，类型 'h' 为小节标题，'p' 为正文
--------------------------------------------------------------------------------
local HELP_SECTIONS = {
  { name='功能总览', items={
    {'h', '▍这是什么'},
    {'p', '  城市经济系统扩展模组：为城市加入 GDP / CPI / PPI、公司、证券与需求的模内经济推演，按月联动演进。'},
    {'h', '▍数据机制'},
    {'p', '  读取官方数据 → 模内模拟 → 模组 UI 展示。不修改游戏本身的金钱与人口。'},
    {'p', '  模组每月收支净额、卖出回款统一进入模拟资金池，买入从该池扣款；首次进入注入一笔启动资金，全部仅在池内结算，可用于公司融资。'},
    {'h', '▍存档隔离'},
    {'p', '  每个存档的数据、界面缩放偏好彼此独立，切换存档互不影响。'},
    {'h', '▍八项统计指标'},
    {'p', '  GDP、CPI、PPI、基尼系数、人均收入、中位数收入、失业率、就业率。'},
    {'p', '  指标页取代原「经济指标走势页」，单图多指数叠加显示。'},
  } },
  { name='统计指标', items={
    {'h', '▍指标图表'},
    {'p', '  单图多指数叠加折线，勾选后同时显示；纵轴随当前显示指标的最大值自动变化。'},
    {'h', '▍图表缩放'},
    {'p', '  所有图表支持 ×1 / ×2 / ×4 / ×8 缩放，按钮位于图表右上；界面设置可整体缩放 0.5×–1.5×。'},
    {'p', '  页面缩放改动在下次打开页面时生效；关闭并重新打开即可看到效果。'},
    {'h', '▍以 GDP 为核心的闭环'},
    {'p', '  GDP 是唯一的「规模锚」：产出法算出 GDP 后，居民总收入 = GDP × 劳动报酬份额（55%），人均再摊到每个人头上。'},
    {'p', '  所以人均收入不是独立算的，而是 GDP 的分配结果；收入模型只决定「分配形状」——谁拿得多、中位数在哪、差距多大。'},
    {'p', '  闭环链条：GDP↑ → 人均收入↑ → 消费↑（消费系数放大消费项）→ GDP↑ 是正反馈；CPI 上涨→GDP 被平减↓、失业上升→收入↓ 是负反馈，两者抵消后收敛。'},
    {'p', '  GDP 增速同时带动 PPI（生产端需求）与失业率（周期性失业），失业率再回灌到收入模型的就业判定，形成「GDP→就业→收入分布→基尼」传导。'},
    {'h', '▍GDP 怎么算'},
    {'p', '  产出法：GDP = 居民消费 + 商业附加值 + 工业附加值，×12 年化后除以 CPI 平减因子（用上月 CPI，防止同月自指）。'},
    {'p', '  商业/工业附加值 = 岗位法基准 ×40% + 逐建筑真实营收 ×60%。居民消费按三级人口 ×(0.35/0.70/1.20) 计，再乘市场消费系数（工资越高、消费越旺）。'},
    {'p', '  人口为 0 时 GDP 归零；CPI/PPI 在首次有居民时才以 100 为基准初始化。'},
    {'h', '▍逐建筑真实营收'},
    {'p', '  官方无「分行业收入/单建筑收入」接口，本模组用官方只读字段估算每栋商业/工业建筑的营收：按建筑等级给基准，乘以官方绩效(getPerformance，1.0=100%)、占地大小与税率。空置建筑按 40% 保底，避免空城 GDP 突变。'},
    {'p', '  这份估算既混入 GDP（60% 权重），也用于公司营收锚定。系数可在 GDP计算代码.md 调。'},
    {'h', '▍CPI / PPI 怎么算'},
    {'p', '  CPI 由「人均产出环比增速」驱动需求压力（收入涨得快→需求旺→物价涨），再叠加供给缺口与均值回归；基尼越高，边际消费倾向越低，通胀压力被折扣。'},
    {'p', '  PPI 由 GDP 增速（生产端需求）与供给缺口驱动。价格传导方向是 PPI→CPI，故 PPI 不反向读取 CPI。'},
    {'p', '  两者都靠均值回归围绕 100 波动，不会单向撞 40 / 400 的边界。'},
    {'h', '▍居民收入模型'},
    {'p', '  工资上限由阶级决定、下限由公司盈利率决定，叠加教育与行业系数。'},
    {'p', '  就业分在职 / 休息 / 离职；在职工资 = 区间随机值 × 工时 × 在职天数 × 波动(0.95–1.20)。'},
    {'p', '  抽样样本是固定的「代表性居民」（每级 24 人，共 72 人），收入变化只来自 GDP、失业率、公司盈利与工时设定，不再因每月重抽而乱跳。'},
    {'p', '  人均收入 = 居民总收入 ÷ 人口；中位数收入按累计权重 50% 处线性插值；两者都强制非负。'},
    {'h', '▍基尼系数怎么算'},
    {'p', '  用两两差值法：G = ΣΣ wᵢwⱼ|wageᵢ−wageⱼ| ÷ (2×平均收入×(总权重)²)。'},
    {'p', '  分母必须是总权重的平方，否则结果会随人口放大而恒为 1（已修复）。失业缓冲人数上升会拉高收入分化，基尼随之变化。'},
    {'h', '▍失业率 / 就业率'},
    {'p', '  失业率 = 结构性失业（岗位缺口）+ 周期性失业（GDP 增速为负时上升）+ 破产缓冲人数占比，钳制在 0.5%–95%。'},
    {'p', '  就业率 = 1 − 失业率，两者始终互补，且与收入模型抽样用的就业比例同口径。'},
  } },
  { name='公司系统', items={
    {'h', '▍诞生条件'},
    {'p', '  人口 > 0、市场需求 > 0、就业需求 > 0，三者缺一不可。'},
    {'h', '▍建筑绑定'},
    {'p', '  每家公司绑定一栋真实建筑（商业或办公）。一栋建筑可绑定 1–20 家公司，数量在「经济设定 → 建筑绑定公司数」指定，默认 1 家；达上限后不会再往该建筑分配新公司。'},
    {'h', '▍营收跟随建筑'},
    {'p', '  公司营收每月按景气度变化，并向其绑定建筑的真实估算营收（官方绩效驱动）收敛 15%：高绩效大楼里的公司营收走高，空置小楼里的公司营收萎缩。'},
    {'h', '▍详情与操作'},
    {'p', '  公司详情可查看经营、股东与财务；「⌖ 定位到建筑」跳转地图；改绑建筑在「修改公司」页操作（见下）。'},
    {'h', '▍可视化改绑建筑'},
    {'p', '  在「修改公司」页点「⚒ 修改建筑」：会先隐藏本模组所有窗口，露出游戏地图。'},
    {'p', '  在地图上直接点选目标建筑 → 弹窗二次确认（显示公司名、坐标、类型、该建筑已绑定数）→ 确认后写回绑定，并自动恢复此前所有窗口。'},
    {'p', '  点空地或提示条上的「取消绑定」可随时退出并恢复窗口；一栋建筑最多绑定 N 家公司（N 在设定中心设定，1–20 家），达上限时无法再绑。'},
    {'h', '▍关系网络 / 破产'},
    {'p', '  公司列表可打开关系网络视图，缩放查看持股关联；经营不善的公司进入破产状态并退出证券市场。'},
    {'h', '▍破产解散 / 失业缓冲'},
    {'p', '  破产公司若满 12 个月仍未结清债务，会自动解散并记入经济日志，绑定建筑被释放。'},
    {'p', '  原员工进入 1–2 年（随机 12–24 个月）待业缓冲期，标记为失业人口并计入失业率，就业率同步下调；缓冲到期后自动回到劳动力市场。'},
    {'h', '▍公司决策模块'},
    {'p', '  独立模块 decisions.lua 每月对冷却结束的公司做一次经营决策，全部记入经济日志。'},
    {'p', '  内部：裁员 / 招人 / 发行债券 / 融资；外部：上市 / 退市 / 向某公司采购 / 贷款 / 与某公司合作 / 拒绝合作 / 收购某公司 / 拒绝被收购。'},
    {'p', '  每次决策后进入 1 个月–3 年（随机 30–1095 天）冷却期。采购、合作、收购等「择优」决策会按公司实力选候选，并叠加随机偏移，可能偶发失误或成功。'},
    {'h', '▍公司转型（市场驱动）'},
    {'p', '  独立模块 market.lua 每月判定：公司若长期亏损，且在其他「需求类别」中存在景气更好、价格更高的行业，有概率转型（亏得越深越倾向转型）。'},
    {'p', '  转型会付出重组成本（侵蚀净资产并部分转为债务），并进入 1–3 年冷却期，避免行业频繁跳动；转型后公司按新行业的景气与价格重新定价盈利。'},
    {'p', '  转型只在不同需求类别间进行（同业景气相同，转型无意义）；若全行业萧条，公司仍会走贷款 / 破产路径。'},
  } },
  { name='证券市场', items={
    {'h', '▍行情与 K 线'},
    {'p', '  个股详情绘制 K 线与 MA5 / MA10，支持 ×1 / ×2 / ×4 / ×8 缩放；股价有涨跌停约束。'},
    {'h', '▍股票崩跌'},
    {'p', '  当上市公司基本面恶化时会触发崩跌：资不抵债、连续亏损 ≥4 个月且净资产缩水、或净资产单月骤降 ≥25%。崩跌幅 12%~30%，可突破常规跌停，列表显示「崩」角标并写入经济日志。利润率已改为向景气度决定的目标值收敛，公司不再轻易破产（破产需连续亏损且资不抵债）。'},
    {'h', '▍即时金额'},
    {'p', '  输入买卖数量后，金额栏即时计算买入成本、卖出回款与收益，无需再点确定。'},
    {'h', '▍模拟资金与融资'},
    {'p', '  个股买卖为纯模拟，不触碰游戏金钱：买入从模拟资金池扣款（余额不足则拦截），卖出回款计入同一池子。首次进入注入一笔启动资金。'},
    {'p', '  在公司详情页点「▣ 融资」，用模拟资金对公司注资：资金池减少、公司净资产增加、玩家获得股份并进入股东结构；资金不足时拒绝。'},
    {'h', '▍债券市场'},
    {'p', '  证券列表页「📜 债券市场」进入。稳健经营的上市公司会不定期发行债券：每张面值 ¤1000、年票息 3%~8%、期限 12~36 个月。价格随发行公司信用浮动。'},
    {'p', '  用模拟资金按市价买入/卖出债券；每月按持仓付息、到期按面值兑付本金，均在同一模拟资金池结算，资金不足时拒绝买入。'},
    {'h', '▍杠杆'},
    {'p', '  滑块调整杠杆倍率，同时放大金额与盈亏（模内约定，非官方融资交易）。'},
    {'h', '▍股民言论'},
    {'p', '  按涨跌幅五档输出：大涨 ≥ +5%、上涨 > +0.5%、平盘、下跌 < −0.5%、大跌 ≤ −5%；大涨出现「赢麻了」。涨红跌绿。'},
    {'p', '  交易设置切换评论式（彩色列表）或弹幕式（自右向左滚动）；言论库存于独立 JSON 槽，可用 econ_chatter 导出。'},
  } },
  { name='需求与设定', items={
    {'h', '▍需求系统'},
    {'p', '  四类货物分区自产：工业区 → 石材 / 木材 / 金属；农业区 → 肉类 / 鱼类 / 蛋类 / 奶类 / 稻米；办公与商业区 → 电子元器件 / 软件。'},
    {'p', '  缺口货物由进口补足，需求满足度会影响人口增减。'},
    {'h', '▍四方联动市场闭环'},
    {'p', '  货物价格由供需决定：玩家建设相关产业 → 自产（供给）增加 → 供过于求 → 价格下跌；供给不足则价格上涨。价格直接进入公司盈利计算，价格低则利润承压。'},
    {'p', '  公司平均工资随自身盈利与行业景气升降；全城平均工资带动消费系数，消费系数带动需求增长；需求增长又反过来拉动盈利与工资，形成闭环。'},
    {'p', '  这条正反馈靠三种约束收敛而非失控：产能增加压低价格、失业率高则工资涨不动、CPI 高则实际消费力下降、价格高则需求回落。'},
    {'p', '  公司详情页显示「平均工资」「人均营收」；需求页的需求量会随消费系数与价格弹性联动变化。'},
    {'h', '▍设定设置导航'},
    {'p', '  顶部导航在「经济日志 / 保存与导出 / 界面设置 / 经济设定 / 兼容管理」间切换。'},
    {'h', '▍经济设定'},
    {'p', '  七项设定随本存档保存，部分设定在下次月度结算时生效。'},
    {'p', '  公司上市：必然(全部公司上市) / 随机(每20年随机放行一批) / 经营(按规模条件上市，默认)。'},
    {'p', '  经济模拟：仅支持模拟模式（真实模式暂未开放，切换时提示）。'},
    {'p', '  公司建设：允许(按行业沿道路建设并绑定子公司) / 否认(不自动建设，默认)。'},
    {'p', '  语言：中文(纯中文) / EN(英文界面) / 本土(内联翻译处理，默认)。'},
    {'p', '  工作时长：6 / 8 / 12 / 自定义(＜24h)；自定义须小于24小时、保留一位小数，工时按8小时为基准折算工资。'},
    {'p', '  每周天数：3 / 5 / 7；按周计算在职天数，天数越多工资按5天为基准比例增加。'},
    {'p', '  建筑绑定公司数：1 / 5 / 10 / 20 家；一栋建筑可同时绑定多家公司，默认 1 家。'},
    {'h', '▍TTEE 兼容标签'},
    {'p', '  TTEE 是本模组缩写。第三方模组可在 plugin.manifest 加 "TTEE": "True" 表明兼容本模组；其建筑 JSON 加 "TTEE": "Farm"/"livestock" 等标明该建筑影响的需求方向。'},
    {'p', '  官方 API 无法读取其他模组的 manifest 或建筑自定义字段，故兼容模组需随包附带一个注册脚本，把信息写入全游戏共享存储，本模组据此识别。'},
    {'h', '▍兼容管理'},
    {'p', '  「设定设置 → 兼容管理」列出所有已登记的兼容模组：显示建筑预览封面、名称、作者、简介与需求方向，并有一个启用/关闭开关（单一按钮两态）。'},
    {'p', '  开关状态随本存档保存，仅控制该模组 TTEE 建筑在需求系统中的自产加成，不改动兼容模组本身。'},
    {'p', '  兼容建筑按「占地大小 ×(等级+1)」提高对应方向货物的自产比例：Farm→农业类、livestock→肉蛋奶、metal/stone/wood→工业原料、electronic/software→办公产品。'},
    {'p', '  模组作者可用随包的 ttee_register.lua.example 模板登记自己的模组，方向值见模板说明。'},
  } },
  { name='操作与命令', items={
    {'h', '▍入口'},
    {'p', '  左侧工具栏经济按钮 → 主菜单：统计指标 / 公司列表 / 证券市场 / 需求系统 / 设定设置 / 查看说明。'},
    {'h', '▍控制台命令'},
    {'p', '  econ 统计 · company 公司 · network 关系网络 · market 证券 · demand 需求 · log 日志 · ui 界面 · export 导出 · settings 设定 · help 本说明。'},
    {'p', '  econ_export 完整 JSON · econ_export_summary 摘要 · econ_chatter 言论 JSON。'},
    {'h', '▍保存与导出'},
    {'p', '  数据随存档自动保存；econ_export 返回完整 JSON（长按可复制），同时写入全局存储槽兜底，重启后仍可取回。'},
    {'h', '▍模组收支与模拟资金'},
    {'p', '  每月结算把居民收入、持股分红、需求盈亏的净额转入模拟资金池，不触碰游戏金钱；资金池可在公司详情页用于融资，经济日志可查看每月明细。'},
    {'p', '  个股买卖同为纯模拟：买入扣池内资金、卖出回款入池，与月度净额共用同一个模拟资金池。真实模式暂未开放。'},
  } },
}

--------------------------------------------------------------------------------
-- 查看说明页：顶部导航切换
--------------------------------------------------------------------------------
local helpDialog = nil
local function openHelpPage()
  if helpDialog and helpDialog.content and helpDialog.content:isValid() then return end
  local dlg = createDraggableWindow{
    title='查看说明', width=772, height=510, pause=false,
    onClose=function() helpDialog = nil end,
  }
  helpDialog = dlg
  local c = dlg.content

  local tabBtns = {}
  local currentPanel = nil
  local function switchTab(idx)
    if currentPanel and currentPanel:isValid() then currentPanel:delete() end
    currentPanel = c:addPanel{ x=0, y=52, width=772, height=458 }

    local sec = HELP_SECTIONS[idx]
    local list = currentPanel:addListBox{ x=14, y=8, width=744, height=442 }
    for _, item in ipairs(sec.items) do
      local kind, text = item[1], item[2]
      local rh = (kind == 'h') and 30 or 24
      local row = list:addCanvas{ height=rh }
      local lbl = row:addLabel{ x=8, y=(kind == 'h') and 4 or 2,
                                width=724, height=(kind == 'h') and 26 or 22, text=text }
      if kind == 'h' and Font and Font.BIG then
        pcall(function() lbl:setFont(Font.BIG) end)
      end
    end

    for k, b in ipairs(tabBtns) do
      b:setText((k == idx and '◆ ' or '') .. HELP_SECTIONS[k].name)
    end
  end

  for i, sec in ipairs(HELP_SECTIONS) do
    tabBtns[i] = c:addButton{ x=14 + (i-1)*126, y=8, width=120, height=36,
      text=sec.name, onClick=function() switchTab(i) end }
  end
  switchTab(1)
end

-- 全局桥接：供 economy.lua 主菜单调用（全局变量跨脚本可见）
_G.TT_ECON_HELP = { open=openHelpPage, sections=HELP_SECTIONS }

-- 备用入口：控制台命令
if TheoTown and TheoTown.registerCommand then
  TheoTown.registerCommand('help', function()
    openHelpPage()
    return '已打开查看说明'
  end)
end
