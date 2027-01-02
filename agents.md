# CRN 开发与探索记录

# Cerulean Railway Network (CRN)

Read the handoff log below before making changes. Update it in Chinese with each code change or technical exploration: decisions, affected files, checks actually run, open questions and next steps. Distinguish offline tests from in-game observations.

The ignored `SignalDesk/` directory is a local reference, not a CRN runtime dependency. Do not import it or assume other checkouts contain it. Keep game access in `luas/`, shared data contracts in `protocols/`, and collected data separate from source. Do not use process-local object addresses as shared IDs.

每次代码更新和路线探索都在这里补记结论、入口、验证和下一步。实验中观察到的事实、设计提议和待验证假设分开记录。

## 2027-01-02：从场景静态数据开始

- 目标：玩家客户端、调度员客户端和服务器预先共享版本化的线路及车型定义。以后通过 WSS 传引用和变化；服务器负责房间及调度权威，Lua 只和本机游戏交互。本轮不实现网络服务。
- 本地参考：SignalDesk 的 `driver.lua` 能从 `TrackNetworkActor` 读取节点、轨道曲线和道岔，从信号属性和实体组件分别取得逻辑信息与显示位置。其控制请求使用的对象地址不适合作为共享 ID；灯色回读也不等于进路锁闭。独立实现，不依赖被 Git 忽略的参考项目。
- 首个实验：用 UE4SS 只读采集当前加载的场景，以科隆至亚琛为首选实测线路。地图瓦片指轨道矢量数据，不提取游戏贴图。待验证跨场景重载的 GUID 稳定性、分区加载覆盖范围、信号编号重复与道岔分支对应关系。

### 实现与依据

- 根 [agents.md](agents.md) 是后续智能体的短入口，本文件名按用户指定为 `agens.md`。参考目录不纳入运行依赖。
- 本机已有 TSW7 UE4SS、共享 UEHelpers 和生成的反射 SDK。核对了 `TrackNetworkActor.Nodes/Ribbons/Junctions`、`NodeGuid/JunctionGuid`、`JctGuid`、`PropertyGuid`、`SignalId/SignalDisplayID`、`NetworkSignalComponent.GetSignalModel` 和 `FFarVector` 等声明。声明不等于 UE4SS 已实测可读。本轮没有修改游戏目录、启动游戏或实际采集。
- [采集指南](luas/CRNCollector/README.md)；[main.lua](luas/CRNCollector/Scripts/main.lua) 负责 Ctrl+Shift+F10、单任务调度和落盘；[scan.lua](luas/CRNCollector/Scripts/scan.lua) 分批只读当前世界轨道、信号、信号模型和扳道器；[records.lua](luas/CRNCollector/Scripts/records.lua) 负责纯数据转换；[capture.lua](luas/CRNCollector/Scripts/capture.lua) 负责 JSONL 及质量统计。对象地址仅在一次采集中做本机关联。默认不改游戏状态，不采实时灯色、岔位、列车等。
- [格式说明](protocols/README.md) 与 [Draft 7 Schema](protocols/route-capture-v1.schema.json) 定义 `crn.route.capture` v1。每轮一份 `manifest` + 七类数据 + `summary`，不合并或覆盖。只读到部分场景也可能 `DONE`，并非可直接发布的线路包。原始 `crn-route-*.jsonl` 与 `.part` 已由 [.gitignore](.gitignore) 排除，样本放 `datas/`。DLC 单车目录只是边界草案。

### 已运行的离线检查

- `texlua luas/tests/route_collector.lua` 通过，见[模拟测试](luas/tests/route_collector.lua)：跨瓦片 ID、负数和零 GUID、同号与双向信号、坐标原点、控制字符、无效数值、不同世界过滤、任务互斥、换图中止且临时文件关闭、后续重新采集。测试中的换图 `ERROR` 属于预期。模拟文件在内存中，不证明真实游戏加载和 Windows 写盘成功。
- Node `JSON.parse` 核对模拟文件首尾及七类计数；临时 `ajv-cli@5.0.0` 编译 Schema，Node 调用缓存的 Ajv 逐行接受 9/9 模拟记录，拒绝全零 GUID、缺长度的曲线及混入灯色的信号。`git check-ignore`、指南链接、类型名与热键检查通过。未添加 npm 运行依赖。
- VS Code 仍提示 `main.lua` 异常关闭路径中 `output.close` 的字段推断问题。模拟错误恢复通过，按用户选择保留当前入口，优先实测；其他 Lua 文件和协议文件本轮检查无报错。环境有 `texlua` 和 Node，终端无独立 `lua`、`rg` 命令。

### 下一步

1. 用户按指南安装并在科隆附近采集，先看 `[CRN]` 日志和首尾两行，特别是候选数与写出数的差异、`issues`、`duplicateIds` 和 `unresolved`。检查异常文件仅保留 `.part`，不要作为完整文件使用。
2. 对比同地点重复采集、重载及迪伦/亚琛采样。核验 GUID、信号 `location` 单位、双向设备、道岔端口、轨道跨瓦片覆盖；`actorName` 不是已核实道岔号。若信号数异常，优先检查轨道归属与 `signalOutsideTiles`。
3. 样本验证后再设计合并与发布、线路预览、车型独立采集和版本协商。服务端、玩家客户端、调度员端及 WSS 尚未实现。

## 2027-01-02：科隆至亚琛首次实测为空，分区兼容与开发联接

- 交接入口：用户已将原 `agens.md` 正文合入本文件，本轮接续合并后的记录，修正顶部失效链接，不另建重复日志。
- **实机事实（旧版）**：读取了本机 UE4SS 日志和 `Mods/CRNCollector/` 下 UTC `170704Z`、`170838Z` 两份原始结果。线路 `/KolnAachen/Map/KolnAachenMap`，两次轨道 Actor、信号属性、信号组件、扳道器候选分别为 101、687、87、104。两次均只写出首尾行，七类计数为 0，只有 `signalOutsideTiles=687`。按键、枚举、写盘和改名已实际执行；`TrainProbe` 的零车辆数不是采集前置条件。
- **推断与处理**：旧版瓦片和设备共同的 `actor:GetWorld()` 地址判断可无声排除全部候选，继而信号无轨道可匹配。未记录到被拒绝 Actor 的实际世界，不把分区世界地址差异写成已证实原因。参考 SignalDesk `driver.lua` 的瓦片枚举、节点 `GetJunction()`、信号所属轨道和模型关联，未引入运行依赖。SDK 声明 `ULevel.OwningWorld`，Lua 实际读取待复测。
- [scan.lua](luas/CRNCollector/Scripts/scan.lua) 先比较当前世界，再检查外层关卡 `OwningWorld`；明确归属其他世界时拒绝。读不到关卡归属才尝试非 `/Game/` 的同线路挂载目录，计入 `routePackageMatch`，该弱匹配仍可能包含同包旧分区。保留逐批换图中止。`outsideWorld`、`levelWorldMatch` 等附首条路径。结合 [records.lua](luas/CRNCollector/Scripts/records.lua)，信号按已采集 `RibbonGuid` 关联，不再强制轨道实例地址相同；零道岔列表时从多分支节点补读，[capture.lua](luas/CRNCollector/Scripts/capture.lua) 用已写出 ID 排除重复回退。格式仍为 v1。
- **本机安装**：[采集指南](luas/CRNCollector/README.md) 补充 Windows Junction。游戏未运行时将原 `Mods/CRNCollector/Scripts` 改名 `Scripts.before-crn-link`，新 `Scripts` 是指向本仓库 `luas/CRNCollector/Scripts` 的目录联接。只联接脚本，不迁移样本，不改其他 Mod。验证联接目标及最新四份脚本内容匹配；重启才会加载变更。
- **离线验证**：[模拟测试](luas/tests/route_collector.lua) 用异地址分区复现旧版瓦片计数失败。改后 `texlua luas/tests/route_collector.lua` 与 `--jsonl` 加 Node 解析通过，覆盖同线分区、旧关卡和异线排除、共享关卡、世界读取错误、同 GUID 不同实例、节点补读与换图恢复；九行结构和七类计数一致。修改的 Lua 文件编辑器无新增错误。
- **待用户实测**：完整启动 TSW7，在同线原位置按 Ctrl+Shift+F10，提供 `[CRN]` 日志和新 `summary`。先看瓦片、轨道段是否写出以及世界筛选诊断，再看信号与轨道关联和道岔覆盖。若仍全部被排除，按首次出现的 Actor 路径继续验证，不要把所有世界混在一起。

## 2027-01-02：科隆至亚琛非空实测与离线线路地图

- **实机事实（用户运行）**：`/KolnAachen/Map/KolnAachenMap` 的 `20270101T172654Z-001` 样本，101 个轨道瓦片、5881 个节点、6089 个轨段、666 个道岔及交叉类设备、687 条逻辑信号、87 个信号实体、104 个扳道器。`levelWorldMatch=292`，证实本次关卡归属判断有效，未用同目录弱匹配。游戏原件不动，向 `datas/` 复制后核对全文件 4475270 字节一致。本轮没有再改 Lua、启动游戏或采集列车。
- **样本离线验证**：13617 行均通过 v1 Schema，唯一首尾与实际计数相符，无同类重复 ID 和缺失引用。所有轨段可绘，6049 段默认可见，40 段隐藏；总长 449.22 公里是轨段累计，不是运营里程。全部 2186 个已定义端口与所属道岔节点匹配；无端口的 38 个设备分别为 Portal 34、Turntable 2、SwitchCrossing 2。按共享端点统计 38 个含轨段的无向分量，最大 5927 段，另有 68 个节点未被轨段引用。两处统计恰好都是 38，未推断因果。远处瓦片 `(10,21)` 有独立短段，保留在全部视图中。不能以此证明线路全覆盖或进路可用。
- **信号定位**：687 条都有 GUID，79 条空号，31 组同号（额外 36 条）。全部可按所在曲线的 `location` 原值定位。对照 87 个实体，直接使用原值的平面偏差中位数约 0.052 米；按厘米解释约 19.28 米，按方向翻转约 7.24 米。预览采用前者。6 个偏差超过 1 米，最大 `04_W101` 约 25.13 米、其次 `02_W11` 约 11.06 米，不能据此修改逻辑点。实体对应的轨段仅分布于 6 个瓦片，分区加载规律和跨重载 GUID 稳定性待另采对照。
- **交付**：[使用与构建](luas/CRNCollector/README.md#离线地图)、[协议注记](protocols/README.md)、[解析与校验](client/map/route.js)、[绘制](client/map/draw.js)、[界面](client/map/map.js)、[模板](client/map/map.html)、[样式](client/map/map.css)、[打包入口](client/map/build.cjs)。在 `client/map` 用 npm 安装锁定的依赖，根目录执行 `node client/map/build.cjs datas/crn-route-20270101T172654Z-001.jsonl` 生成本地单文件 `datas/crn-map-20270101T172654Z-001.html`；不带样本可生成空查看器。[.gitignore](.gitignore) 排除本地依赖与预览产物，不依赖 SignalDesk。三处城市取景是人工近似值，未采站台。
- **离线检查**：`node --test client/map/route.test.cjs` 四项通过，覆盖反向同号信号、端口及缺引用、分离轨段、非法文件。Node 独立核对原始样本、曲线、端点与连通性。浏览器实测本地 HTML，桌面与 390×844 截图及画布像素非空；测试沿线取景、平移、缩放、图层、同号搜索、误差定位、全部轨道和主线路概览、错误文件保留旧图和重新导入。未验证游戏实时状态。
- **下一步**：独立只读列车采样，优先从玩家驾驶席确认所属车，读取当前编组的单车定义路径、顺序、反向标志和车体几何；再对照门位及动画类。先用已熟悉的 BR422，之后以另一车型验证通用性。线路、车辆定义和实时状态分开，不共享本机对象地址或 DLC 资源本身。

## 2027-01-02：驾驶席列车元数据采集，待 BR422 与 BR406 实测

- **用户确认**：当前科隆至亚琛离线地图可用，仅供开发参考，不作为正式上线地图。此次仅做独立的列车静态样本，不改地图、不开网络、不启动游戏。
- **接口依据**：本机 TSW7 生成的 SDK 中 `ESeatRole.Engineer=1`、`EActorConnectionIterationMode.FrontToBack=2`，`ARailVehicle` 声明 `CreatedFromPtr`、`CreatedFrom` 和 `RailVehiclePhysicsComponent`。BR422 的模型头文件含 `RailVehicleDoorComponent`，其基类是 `DoorV2Component`；旧 `DoorComponent`、`DoorBaseComponent` 是另外两条继承链。已核对 `Side/Type`、`ViewActorAsset`、`VersionNumber`，现有 SDK 搜索没有命中同类 BR406 动画头文件。参考本机 SignalDesk 的座位、编组读取和历史 BR422 模板实验，不复制其配方、不把静态声明或旧实验当作 CRN 实测。
- **实现**：[train.lua](luas/CRNCollector/Scripts/train.lua) 仅从本地玩家司机位所属车读取 1 至 32 节编组，先同批测原点间距和前向，再每批一个车节读 RVD、模型/视图、门和骨骼/动画类，单类超过 96 项跳过并报告。全列初末及各自采集时核对停车，逐批重新确认世界、座位与编组顺序。只缓存数据与本次本机地址比对值，文件不含地址、绝对位置、门开度或 DLC 文件。不自动加载资源、不 Hook、不生成车辆。两种车型不预设节数、门位或固定路径。`reverseEstimated` 是估计，长度保留原值待验证。
- **入口与契约**：[main.lua](luas/CRNCollector/Scripts/main.lua) 新增 Ctrl+Shift+Y，原 Ctrl+Shift+F10 不变。[capture.lua](luas/CRNCollector/Scripts/capture.lua) 共享分批 JSONL 输出，独立 `crn.train.capture` v1，见[说明](protocols/README.md#列车采集-v1)、[Schema](protocols/train-capture-v1.schema.json)和[指南](luas/CRNCollector/README.md#列车采集)。`.gitignore` 排除 `crn-train-*.jsonl` 和 `.part`。已只读核实游戏目录联接下五个脚本与仓库一致，其他本机 Lua Mod 未搜到直接注册 Y 的同类语句，仍须重启实测。
- **离线验证**：`texlua luas/tests/train_collector.lua` 与 `texlua luas/tests/route_collector.lua` 通过，复用[内存主机](luas/tests/collector_host.lua)。[列车模拟](luas/tests/train_collector.lua)覆盖四节、八节、末端司机位、同 RVD、多种门名、反向、软路径回退、移动/离席/换图/换编组拒绝、部分视图缺失、任务互斥及中断后重采；[线路模拟](luas/tests/route_collector.lua)回归原入口。Node 调用地图依赖中的 Ajv：完整列车模拟 26 行逐行通过，核对首尾、车序、覆盖率和计数，拒绝五类负例；有缺项的四节样本仍可校验，线路 v1 模拟 9 行通过。修改的 Lua、Schema 编辑器检查无报错（包括先前 `output.close` 推断提示）。模拟门数无实车意义。
- **下一步**：用户重启后先后在停车的标准 BR422 和 ICE 3M（BR406）司机位各按一次 Ctrl+Shift+Y，保留 `TRAIN DONE` 和 `TRAIN PARTIAL` 的原件。按日志路径读样本，核查定义/视图覆盖、原点距与长度单位、尾车方向、门组件名称及动画类差异。`SeatRole`、`GetOwner`、TArray 封送及两种车型的具体数据仍待实机确认。若不匹配，先看 `[CRN] ERROR` 或首个缺项，不切换为搜最近车辆；后续再对照另一端采样，标定逻辑门位与动画绑定。

## 2027-01-02：BR422、ICE 3M（BR406）首轮实机样本代码校验

- **用户实测**：科隆至亚琛场景 `032842Z-001` 和 `032936Z-001` 两份完成文件均为 `FrontToBack`，司机位均在第 1 节。游戏原件保留，本地 `datas/` 副本与其全字节一致（10961、23748 字节），`git check-ignore` 已确认排除。未修改 Lua、地图、Schema 或游戏文件，未重新运行游戏。
- **校验实现**：[validate-train.cjs](protocols/validate-train.cjs) 使用 Ajv 8 校验 v1，另查首尾、车节次序、座位和组件归属、挂载目录、计数与覆盖率；保留 `PARTIAL`，分类和车体间距只做观察。见[命令与指标](protocols/README.md#列车样本校验)。两份游戏原件及副本均通过，分别 54、128 行，`issues` 空。独立 Node 断言逐节核对车序、RVD、末节估计反装、左右侧与名称、每车同类组件名无重复、外壳/内饰和动画路径。12 节均由 `CreatedFromPtr` 取得定义，定义版本读数全为 0，声明视图与运行时类 12/12 相符；两型 12/12、20/20 骨骼组件均有网格和动画类路径。BR422 首尾 RVD 不同但视图类相同，不能以视图类代替 RVD 身份。
- **门的口径**：BR422 的 36 条中有 4 个 `DoorManager`，32 个明确门组件按车节为 10/6/6/10，左右乘客门候选共 24（各 12）。ICE 3M 的 98 条中有 8 个管理器，90 个明确门组件按车节为 12/11/11/11/11/11/11/12，左右乘客门候选共 32（各 16），另含贯通、车厢内、静音区及驾驶室等名称。未实测任何开度或动画绑定；不要按总行数或仅按 `typeRaw=1` 分配门位。
- **几何观察**：若按米解释 `couplerLengthRaw`，整列相加约 70.61/200.70 米，中间车相邻原点距离与长度半和相差不足 0.02 厘米，端车与中间车接合处半和分别多约 206.77/31.99 厘米。实测端部相邻原点距约 1558.48/2502.51 厘米；方向均只有最后一节估计反装。单次直线距离读数不能推出各车精确前后端距或确认 `approximateLengthRaw` 单位，保留原始读数。
- **离线检查**：`node --test protocols/validate-train.test.cjs` 三项通过，复用 Lua 完整及缺项模拟，覆盖重用 RVD、尾车司机、门管理器、缺测及 14 个反例；另对实测 BR422 内存副本做 20 个反例，均按预期拒绝。下一步可对同列换端、同车重载再采，对照车序和间距；独立验证左右客门开关时与动画字段的对应关系，暂不发布车型库。

## 2027-01-02：BR406 无原车静态映射，待游戏实测

- **输入与边界**：只使用用户的 `032936Z-001` 列车采集及本机已安装的 ICE 3M DLC，不要求场景中有原车。保留八节的车序、估计反向和七段实测原点距，首尾原点相距按累计值约 174.20 米，非列车总长。首尾外壳同一网格但内饰不同。首轮只映射 20 个已采骨骼组件（两端各 4，中间各 2），不读源车视图，不生成 RVD 对应的原生物理列车或视图 Actor，不接入网络、运动、车门动画或独立静态网格。参考本地 SignalDesk 的接口经验，无运行依赖。
- **本机准备**：[prepare-br406.cjs](protocols/prepare-br406.cjs) 复用 v1 校验，输出同目录的固定列数据表 `crn-br406-preview-v1.tsv`；[.gitignore](.gitignore) 排除此产物。已从仓库样本和游戏目录原件各生成一份，核对表和联接下七个脚本字节一致。未修改游戏资源、其他 Mod 或采集原件，未启动游戏。新检出需自行准备可信样本和对应 DLC，见[实测指南](luas/CRNCollector/README.md#br406-外观实验)。
- **入口**：[main.lua](luas/CRNCollector/Scripts/main.lua) 仅手动 Ctrl+Shift+O（字母 O）触发，复用游戏线程调度和互斥。[br406.lua](luas/CRNCollector/Scripts/br406.lua) 解析受限表、按每节中心前后各 6 米取切线、核对视图组件继承覆盖、父级变换、网格路径和材质。原点距暂按沿轨距离使用，未处理超高；插槽或绝对变换不猜测。[br406_session.lua](luas/CRNCollector/Scripts/br406_session.lua) 核对缓存中的八个具体单车条目，确认后仅对首车请求一次本机内容，查询外壳可加载性和双向轨道；再次确认才阻塞解析全列，再次选轨，创建无碰撞、无模拟的骨骼代理。失败回滚、手动/超时/换图清理仅针对本轮代理，另设引擎寿命。不能把请求返回当作加载或回收成功。
- **离线验证**：Node 逐项比对实测表和 20 个引用、拒绝 BR422 等 6 个错误输入；`texlua luas/tests/br406_preview.lua` 及传入游戏目录表的演练通过。[模拟测试](luas/tests/br406_preview.lua) 与[入口主机](luas/tests/collector_host.lua) 覆盖模板继承和插槽拒绝、轨道单向失败、尾车反装、内容未就绪、缺目录项、最后一节错配不创建、部分创建失败清理、换图拒绝、互斥与手动移除。原线路和列车 Lua 测试、`node --test protocols/validate-train.test.cjs` 通过。模拟 `CREATED` 不表示 TSW7 已成功渲染。
- **下一步**：用户在无原车、可丢弃的自由漫游场景按指南验证 `ARMED`、`REQUEST_RETURNED`、`READY`、`MATCH`、`CREATED`、`CLEARED`，不保存。首要核实 ICE 3M 的缓存目录是否有八个单车、首车请求能否准备所有依赖、模板与实车采集能否逐个匹配，以及实际贴轨、首尾与清理。保留首个错误和截图；不要用生成原车、放宽路径或跳过错配来替代验证。

## 2027-01-02：BR406 生成反馈、MySQL 房间模型与联机协议起点

- **用户实机反馈**：BR406 生成没有问题。未另行复核本次游戏日志、清理、动画或联网行为，不将外观成功扩展成其他结论。本轮未改 Lua 或地图。
- **用户要求与实现边界**：先交付 SQL，用户之后再提供授权 MySQL。当前没有连接外部库、写正式数据或启动 WSS 服务。[服务端说明](server/README.md)含迁移顺序、权限、调用参数、保留策略与独立复现命令。[联机草案](protocols/room-v1.md)及[协议入口](protocols/README.md)区分 Lua、驾驶员端、调度员端、房间服务；10 Hz 内存转发、每 5 秒批量入库和心跳超时是建议，定时器与端到端运行未实现。
- **数据库**：[001_initial.sql](server/sql/001_initial.sql) 面向 MySQL 8.4 / InnoDB，10 表。`users` 邮箱唯一，仅存 Argon2id PHC 字符串，实际哈希、校验和登录由未来应用层负责。每个房间固定线路修订和车型库修订，`room_devices` 按房间、类型和短 ID 保存设备权威目标，白名单及初值来自发布包，未知为 NULL，不表示通行许可。`trains` 保存编组、归属及逐车体检查点，`positions` 只存低频玩家位置历史，步行不释放列车。
- **事务与同步**：[002_room_commands.sql](server/sql/002_room_commands.sql) 负责授权、代次、串行房间序号、请求去重和 `device.changed`、`train.claimed`、`train.released` 事件；每房间一人一列活动车，生成 UUID 不复用，先清理再换车。[003_room_sync.sql](server/sql/003_room_sync.sql) 提供开房、入房、只读一致性快照、每页最多 256 个事件和批量位置存储。可靠事件与高频位置分流，服务端根据已认证连接填写身份。清理原因 `timeout/room_closed` 只能由服务端内部任务调用。
- **离线验证**：在无网络、无发布端口、临时内存数据的 MySQL 8.4.13 容器实际执行三个迁移及[场景测试](server/tests/mysql.sql)，末行 `CRN MySQL checks passed`。覆盖账号约束、同线路两房、未知值、权限与版本、重复请求、非法目标、编组姿态、认领冲突、离席步行、重连和释放换车。额外复现过同时间戳历史记录误使旧代次列车帧落库，已改为独立查当前代次并纳入测试；复测旧批次两项写入均为零。示例 JSON 和文档链接通过。未验证真实并发压力、实际账户哈希或游戏联网。
- **下一步**：用户授权后先核对目标服务器版本、空库及 `CREATE ROUTINE` 权限，不把测试脚本导入正式库。确定服务端技术栈，实现认证、WSS 房间订阅与快照交接、内存帧过滤与定时存储。Lua 需要验证如何区分玩家新生成的原生编组、AI 与代理，以及确认真正清理；不能仅以离开座位或视图暂时卸载作释放依据。运行计划、进路锁闭与占用后续单独设计。

## 2027-01-02：单场景双驾驶员联测与独立主机部署

- **用户约束更新**：一场景仅一个房间，替代上面的同线路多房间提议。用户授权本机 Docker 开发，后续改为由用户在另一台公网机器部署服务端，外部仅使用 4 或 5 位高端口。未启用本机 VPN/公网监听，未改防火墙、路由器或证书信任库，未登录公网服务器。
- **本机**：[开发说明](server/README.md)、[准备脚本](server/prepare-dev.ps1)、[开发 Compose](server/compose.yaml) 和 [授权](server/dev-grants.sql)。创建 `crn-dev-db-1` 和独立持久卷，MySQL 8.4 仅映射 `127.0.0.1:33306`，10 表 9 过程，应用用户只授 SELECT/INSERT/UPDATE/EXECUTE。首次开发实例只读挂载和撤销授权遇错，改分文件挂载并仅重设专属 crn 账号，补执行授权成功。Node 服务已在 `wss://127.0.0.1:28443/crn` 启动（源码后续增加部署路径，再启动取最新）。`server/.local` 是本机凭据与证书，不进 Git。不要输出邀请或密码。
- **服务端**：[场景初始化](server/src/seed.ts)、[连接](server/src/db.ts)、[消息](server/src/messages.ts)、[WSS](server/src/index.ts)、[协议](protocols/room-v1.md)。`rooms.route_id` 唯一，组合外键绑定修订。科隆至亚琛 GUID 按类别排序初始化 687 信号和 666 道岔类设备，未标定状态为 NULL，不承诺调度控制。邀请注册、Argon2id、登录入房、单进程快照和可靠命令串行、事件重放和补快照、帧转发、5 秒批量存储、30 秒断线保留。首版只对受邀朋友开放，不支持多服务实例。
- **驾驶端**：[使用](client/driver/README.md)、[构建](client/driver/build.ps1)、[会话](client/driver/Session.cs)、[通信](client/driver/Transport.cs)、[本机桥](client/driver/Bridge.cs)。无新 .NET SDK，使用系统 Framework 4.8 x64、WPF，服务器身份固定为 EXE 同级 `server.cer`。游戏 [live.lua](luas/CRNCollector/Scripts/live.lua) 由 [main.lua](luas/CRNCollector/Scripts/main.lua) 轮询，带时效、序号和会话的 TSV。`Ctrl+Shift+U` 本地确认自己的车，标准 BR422 / BR406 停车司机位认领，离席不释放，视图暂缺不作销毁。仅 [BR406](luas/CRNCollector/Scripts/br406_session.lua) 支持可选近距离单列代理，约 1500 米，无插值、车门同步和人物模型。联接下八个脚本及表已核实。
- **公网发行**：[部署步骤](server/PLAYTEST.md)、[Linux 脚本](server/deploy.sh)、[主机 Compose](server/compose.host.yaml)、[镜像](server/Dockerfile)。Windows [打包脚本](package-playtest.ps1) 已生成 `datas/crn-server-playtest.zip` 和 `datas/crn-driver-playtest.zip`，分别验证 18 和 11 个白名单条目，不含服务器证书、邀请码、私钥、原始 JSONL。服务端自带最小设备目录；用户部署后单独提供远端 `.host/server.cer` 和邀请码。默认回环，显式 `CRN_BIND=0.0.0.0 CRN_PUBLISH=28443 sh deploy.sh` 才对外发布单一 TCP 高端口；MySQL 仅容器内网。
- **验证**：临时 MySQL 全部场景断言（包括跨修订单场景唯一）、TypeScript 编译及消息测试、Node `server/tests/live.ts` 双 WSS 真实注册、重连、认领、五秒存储和释放通过；开发库含随机 `.invalid` 测试账号和测试事件。WPF 内存加载、目录检测和 `client/driver/build.ps1 -Test` 通过。Lua 模拟 [live.lua](luas/tests/live.lua)、原线路、列车及 BR406 测试通过。Windows MSYS 的 OpenSSL CRLF 曾造成首次隔离演练的数据库认证失败，已改成无换行 48 字节；独立 `crn-host-check2` 在本机回环 38443 跑 Linux API + MySQL 容器，初始和重复部署均健康，Windows 驾驶端读取模拟 Lua 帧后真实注册、快照、认领、步行及释放通过。演练服务已停止，保留对应卷与忽略目录。本轮未运行真实游戏，未验证公网入站、双机渲染和原生对象销毁识别。
- **下一步**：用户在另一主机按指南部署，先用两台客户端走步行、单列 ICE 3M、低速、离席和清理；对照 UE4SS 日志确定载图与原车生命周期，再考虑平滑插值、自动识别玩家生成、多车代理及设备标定。暂勿把模拟结果作为游戏联机成功。

## 2027-01-02：纽伦堡至维尔茨堡、BR440 与 ICE 1 双场景联测

- **用户实测数据**：`081104Z-001`、`081249Z-001`、`081550Z-001` 同属 `/NurnbergWurzburg/Map/NuernbergWuerzburgMap`。三个完成文件无覆盖复制到 `datas/`，逐字节核实（10302979、9483、32297 字节）。线路 30827 行通过 v1，189 瓦片、13601 节点、14154 段均可绘、1317 道岔类设备、1517 逻辑信号、24 实体、23 扳道器；无重复 ID、缺引用或端点错配。4559 个已定义端口匹配，52 个无端口（45 Portal、4 SwitchCrossing、3 Turntable）。同号额外 26 条。实体偏差超过 1 米的两处为 `NRTD_Esig_24F` 和 `NRTD_Esig_24FF`，约 7 米。开发参考地图 `datas/crn-map-20270102T081104Z-001.html` 浏览器像素非空，包含隐藏项的全部视图 14154 段。未证实全线覆盖或调度控制能力。
- **列车数据**：BR440 四节 40 行，RVD/视图 4/4，14 条门记录，20 个骨骼组件都有动画类，估计第 3、4 节反装。BR401 十一节 184 行，RVD/视图 11/11，125 条门记录（含 78 条 `DoorV2Component` 和 9 个管理器），46 个骨骼中 44 个有动画类，两端 `CouplerF` 无动画类。两型 `issues` 为空；门记录不是客门数。ICE 1 第 2、4、5 节同一 RVD，11 节按 9 个定义编号，末节估计反装。未验证门动作。
- **共享目录**：[playtest-v2.tsv](protocols/playtest-v2.tsv) 为唯一联测源，保留旧 ID，按完整 RVD、顺序及朝向识别，不按节数区分 BR422 与 BR440。四份实车样本逐车核对，新车 15 个视图、34 个主体网格匹配。`view` 行只作本地模板核验。原始 JSONL 和本地生成物不进 Git。`Ctrl+Shift+O` 仍仅为 BR406 静态预览。联机 [Lua 桥](luas/CRNCollector/Scripts/live.lua) 与[代理](luas/CRNCollector/Scripts/br406_session.lua) 增加 BR440 和 BR401，分别 10、24 个外壳、内饰和驾驶室组件，不含额外钥匙、车钩、门动画。与 BR406 共用 1500 米内最近一列代理，BR422 只传数据。换世界清理再重新准备，未确认清理不继续创建。
- **服务端与升级**：[配置](server/src/config.ts)、[初始化](server/src/seed.ts)、[消息校验](server/src/messages.ts)、[服务端](server/src/index.ts)、[联机协议](protocols/room-v1.md)。保持一场景一房，WSS v1、线路修订 1、车型修订 2。各房独立成员、队列、重放、帧和检查点。首次开新房补齐旧普通司机，不复制调度权限。本机原房间 1 序号 8 在升级时保留，新增房间 6（外部不可写死），1353/2834 设备。正常回环开发 WSS 28443 已重启。原演练项目 `crn-host-check2` 的旧卷升级后健康，38443 仅回环，演练完成已停。公网未操作。参见[主机步骤](server/PLAYTEST.md)。
- **客户端部署**：[驾驶端](client/driver/README.md)、[目录加载](client/driver/Catalog.cs)、[构建](client/driver/build.ps1)。WPF 登录前选择场景，自动重连保持所选线路，CRN2 本地桥拒绝旧版和异线。原开发 EXE 被占用，已输出 `client/driver/bin/multiscene/CRNDriver.exe` 和本机证书；通过从字节加载程序集验证两项切换和标题，避免文件锁。目录表已同步至联接的 `Scripts/`。已核对[打包脚本](package-playtest.ps1)输出的服务端 19 项、驾驶端 12 项，目录相同，不含原件或机密。两端需同步更新并重启游戏。
- **验证边界**：真实 MySQL、Node 双线路四连接 [live.ts](server/tests/live.ts) 验证同账号跨场景、隔离广播与存储、认领、重连、释放、补发。`node --test server/tests/messages.test.ts`、TypeScript 编译、`texlua luas/tests/live.lua`、`texlua luas/tests/br406_preview.lua` 和原列车模拟通过；本机与升级容器的 Windows 驾驶端使用模拟 Lua 帧分别验证 BR422、BR440、BR401 的登录、快照、认领、离席及释放。未操控正在运行的 TSW，未实机验证新车 DLC 加载和双机外观。下一步两个玩家同选新线路，用标准 BR440 和 11 节 ICE 1 依次核对 `LIVE`、`MATCH`、`NETWORK_CREATED`、`CLEARED`，尤其验证 BR440 中间车朝向和 ICE 1 首尾内饰。
