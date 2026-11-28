# 城市经济系统扩展模组（TheoTown Lua Script Plugin）

一个可直接安装进 TheoTown 安卓端的 Lua 脚本插件，为城市加入一套**纯模内推演**的经济系统：GDP 与统计指标、公司体系、证券市场、需求系统，按月联动演进。

> 模组只读调用官方接口获取人口、岗位、收入等数据，**不修改游戏本身的金钱与人口**；所有经济数值都是独立的模拟数据，随存档保存。

---

## 一、功能特性

### 1. 统计指标
- 8 项指标：**GDP、CPI、PPI、基尼系数、人均收入、中位数收入、失业率、就业率**。
- 单张多指数折线图，可逐项开关指标、全选/全不选。
- 开局全部为 0，随月份推进逐月累积历史数据。

### 2. 经济图表
- GDP / CPI / PPI 叠加走势图，支持周期切换。
- 所有图表支持 **×1 / ×2 / ×4 / ×8** 四档缩放。

### 3. 公司系统
- 公司列表与详情页，可编辑公司、查看关系网络、一键定位到绑定建筑。
- **一家公司绑定一栋真实建筑**（商业楼或工业楼），不重复占用。
- 公司诞生需同时满足三个条件，**缺一不可**：
  1. 人口 > 0；
  2. 市场需求 > 0（存在 `need > hold` 的缺口）；
  3. 就业需求 > 0（存在商业或工业岗位）。
- 员工总数按劳动年龄人口自动配平；含贷款、融资、上市、破产、收购等月度决策，破产公司显示后缀。

### 4. 证券市场
- 证券列表、K 线图、交易模拟、股民言论。
- 股价有涨跌停约束；市场参数可在设置页调整。

### 5. 需求系统
- 多货物类别的需求进度条（分段显示），随月份演化并反馈到公司决策。

### 6. 经济日志
- 记录公司成立、破产、收购、政策变化等经济事件。

### 7. 界面与数据
- 所有页面为**可拖动窗口**，统一 UI 缩放（0.5× ~ 1.5×，存于当前存档）。
- 内置空白预览页，便于在设置缩放时实时查看布局。
- 保存跟随存档；支持控制台命令导出 JSON 数据。

---

## 二、文件结构

| 文件 | 作用 |
| --- | --- |
| `main.json` | 插件声明，脚本入口指向 `economy.lua` |
| `plugin.manifest` | 新版客户端导入校验所需 |
| `economy.lua` | 核心脚本（约 2900 行），全部功能实现 |
| `preview/` | 版面调试用的 HTML 预览页，**不随插件运行、不进安装包** |

安装包 `theotown-mod.zip` 的根目录只包含前三个文件。

---

## 三、安装方法（安卓端）

1. 下载并解压 `theotown-mod.zip`。
2. 在 TheoTown 的插件目录下新建一个独立文件夹（例如 `城市经济系统扩展`）。
3. 把 `main.json`、`plugin.manifest`、`economy.lua` 三个文件放进去。
4. 重启 TheoTown，进入任意存档即可看到经济按钮。

> 常见目录：`Android/data/com.Codexcraft.TheoTown/files/...` 下的插件/下载目录，具体以你的客户端版本为准。若导入失败，优先确认 `plugin.manifest` 是否存在且位于同一文件夹。

---

## 四、使用说明

### 入口按钮
左侧原生工具栏**第 6 格**（`x=4, y=140, 28×28`），图标优先使用经济类图标，缺失时回退为城市图标。点击后弹出主菜单，共 8 项：

| 菜单项 | 说明 |
| --- | --- |
| 统计指标 | 多指数折线图 |
| 经济图表 | GDP/CPI/PPI 叠加走势 |
| 公司列表 | 公司管理与详情 |
| 证券市场 | K 线与交易 |
| 需求系统 | 需求进度条 |
| 经济日志 | 事件记录 |
| ⤓ 保存与导出 | 数据导出与说明 |
| ⚙ 界面设置 | 统一缩放与预览 |

### 控制台命令

| 命令 | 作用 |
| --- | --- |
| `econ` | 打开统计指标 |
| `chart` | 打开经济走势图 |
| `company` | 打开公司列表 |
| `network` | 打开公司关系网络 |
| `market` | 打开证券市场 |
| `demand` | 打开需求系统 |
| `log` | 打开经济日志 |
| `ui` | 打开界面设置 |
| `export` | 打开保存与导出页 |
| `econ_export` | 输出完整 JSON（可复制），并写入全局存储槽 |
| `econ_export_summary` | 输出关键统计摘要 |

---

## 五、数据机制

- **保存**：数据存放在 `City.getStorage()['ttEcon']`，天然跟随存档，各存档之间完全隔离。
- **开局归零**：新存档创建时，价格、指标、历史、需求等全部为 0；CPI/PPI 在首次有居民时才以 100 为基准初始化。
- **公司绑定**：通过 `City.countBuildings()` / `City.getBuilding(i)` 枚举建筑，用 `Tile.getBuildingDraft(x,y)` 及 `draft:isCommercial()` / `isIndustrial()` 筛选类型；`pickFreeBuilding` 保证一栋建筑只绑定一家公司。
- **导出**：Lua 没有直接写文件/剪贴板的接口，采用双轨方案——控制台执行 `econ_export` 获得完整 JSON（带循环引用保护），同时写入 `TheoTown.getFileStorage()` 全局槽作为兜底。

---

## 六、技术实现要点

- 使用官方 GUI 组件（`GUI.createMenu` 及 `addButton/addCanvas/addLabel/addLayout/addListBox/addPanel/addSlider/addTextField/addIcon/addTextFrame`）拼装界面，无外部组件库。
- 图表为 Canvas 自绘，通过 `Drawing.drawRect/drawLine/drawCircle/drawText` 与 `onDraw` 回调绘制。
- 官方无 `onTouch`，窗口拖动由 `onUpdate` 轮询 `getTouchPoint()` 实现。
- 因无容器级递归缩放 API，采用 `wrapScaled` 代理递归缩放子组件的坐标与尺寸。
- 生命周期入口：`script:init`、`script:enterCity`、`script:buildCityGUI`、`script:nextMonth`；按钮通过 `TheoTown.postpone` 兜底注入。

---

## 七、注意事项

- 沙箱环境没有 TheoTown 本体，功能已通过 Lua mock 冒烟测试与端到端验证，但**仍建议实机验收**：打开商业/工业建筑后确认公司是否按建筑诞生、图表开局为空后是否随月度累积、控制台 `econ_export` 是否能拿到 JSON。
- 建筑被拆除后，已绑定坐标会保留；下次枚举时不会主动清理，属于可接受的最终一致性策略。
- 本模组为单机用途，`plugin.manifest` 中 `multiplayer` 设为 `false`。

---

**作者**：enderafter＆Deepseek　　**版本**：1
