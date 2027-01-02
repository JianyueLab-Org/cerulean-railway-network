# CRN 预共享数据

联机消息、快照与增量、服务器权威和认领生命周期见[房间协议 v1 草案](room-v1.md)。本页只描述采集与预共享。

当前定义的是**原始线路与列车采集格式**，不是已发布的数据包或实时网络协议。玩家端、服务端和调度员端将来应预装相同修订的线路与车型目录；房间只需协商版本、引用已知对象并同步变化。一次采集没有证明全线或车型覆盖，也不分配正式的网络 ID。

## 线路采集 v1

[采集方法](../luas/CRNCollector/README.md) · [逐行 JSON Schema，Draft 7](route-capture-v1.schema.json)

UTF-8 JSON Lines，每行一个对象，不是 JSON 数组。第一行必须是唯一的 `manifest`，最后一行必须是唯一的 `summary`，中间是下表七类记录。逐行 Schema 不检查行序、行数、引用和覆盖率；读入端还应核对首尾、逐类计数和引用。拒绝不支持的版本、缺尾或计数不符的文件。

`manifest` 固定 `format = crn.route.capture`、`schemaVersion = 1`、`scope = loaded`、`coordinates = tsw-far-cm`。`world` 是游戏世界对象路径，`routeId` 是其包路径，`capturedAtUtc` 是采集开始时间。包路径用于区分样本来源，不代表 DLC、游戏构建或线路内容版本。不同版本的样本不要直接合并。

| `kind` | 关键字段 | 含义与限制 |
| --- | --- | --- |
| `tile` | `id`, `worldLocation`, `gridX`, `gridY` | 一个轨道网络 Actor 的对象路径和原始世界位置；名称无法解析时省略网格索引。路径只用于采集分组。 |
| `node` | `id`, `tileId`, `position`, `junctionId` | 轨道节点。坐标读取失败时仍保留身份；非道岔节点可无 `junctionId`。 |
| `ribbon` | `id`, `tileId`, `startNodeId`, `endNodeId`, `start`, `tangent`, `lengthCm`, `shownOnMap` | 有向轨道段。端点可跨瓦片；保留地图隐藏段以供拓扑检查。无曲线时省略切线和长度。 |
| `junction` | `id`, `tileId`, `class`, `manual`, `ports` | 道岔或交叉设备。`ports` 以引擎连接字段为键，保存 `ribbonId` 与 `start` 端标记。支持普通、三开、交叉、单式和复式交分；未知类型保留身份。 |
| `lever` | `junctionId`, `actorName`, `manual`, `stateCount`, `position` | 关联道岔的实体控制部件。`actorName` 是诊断名称，不是已核实的现场道岔号。档位数不说明对应的分支。 |
| `signal` | `id`, `number`, `displayId`, `class`, `ribbonId`, `location`, `bidirectional`, `direction`, `hidden`, `routeCount` | 逻辑信号。保留游戏内部编号和显示编号；`location` 为 `Location` 原值，单位和沿轨解释待标定。双向信号不强加方向。 |
| `signalModel` | `signalId`, `class`, `position` | 已关联逻辑信号的实体 Actor 类与位置；实体位置不是逻辑停车点。 |

### 标识与坐标

- `node`、`ribbon`、`junction` 分别使用 `NodeGuid`、`RibbonGuid`、`JctGuid`。GUID 按 A/B/C/D 四个无符号 32 位字依次编码为 32 位大写十六进制，全零无效。按线路、类别和 ID 查找，不以枚举序号、内存地址、坐标或显示编号为主键。
- `signal.id` 优先用 `PropertyGuid`，缺失或全零时临时采用 `anchor:<ribbonId>:<location>:<方向或both>:<number>`。把整个值作为不透明字符串；同号和冲突记录照常保留。回退值及 GUID 跨次稳定性都需要复测。
- `position`、`start` 使用 TSW 远空间厘米坐标，`x`、`y` 必填，`z` 可选。实体的局部位置已加当批世界原点，节点和轨道起点直接使用引擎远空间读数。不要再加瓦片偏移或玩家位置。`tangent` 是二维方向量，不是坐标。
- 二维预览可用二次贝塞尔近似：起点取 `ribbon.start`，终点查 `endNodeId` 对应的 `position`，控制点取 `start + tangent * lengthCm / 2`。缺端点或缺曲线时保留拓扑并跳过该段曲线，不能据此推断精确轨道里程、坡度或行驶许可。
- [离线地图](../luas/CRNCollector/README.md#离线地图)对 `0 <= signal.location <= 1` 的信号尝试将原值直接作为上述曲线参数，不因 `direction` 反转；超出范围或缺几何时不猜位置。科隆至亚琛首份非空样本与 87 个实体对照，平面偏差中位数为 0.052 米，6 个超过 1 米。这是单样本预览规则，不是其他线路的单位约定或停车点精度保证。

### 数据质量

`summary.counts` 为各类实际写入行数，包含重复行；`duplicateIds` 统计同类重复 ID 的额外行数。`unresolved` 按目标类别统计文件结束时仍无定义的不同节点、轨道段、道岔和信号 ID 数，不是缺失边数。缺失引用不等于目标不存在。

`issues` 按原因计数，例如 `repeatedSignalNumber`（同号额外行）、`fallbackSignalId`、`noPosition`、`noCurve`、`noPorts`、`signalOutsideTiles`、`unlinkedSignalModel`，以及按读取阶段记录的异常。每类异常首条详情见控制台。零告警也不能证明所有分区已加载或所有道岔端口都已标定。

[预览读取器](../client/map/route.js)独立校验每行、首尾、计数、同类 ID 和引用。端口匹配是指按 `port.start` 在关联轨段选出的端点，其节点的 `junctionId` 与当前设备一致；只统计有定义的端口。连通分量仅按可绘轨段共享的节点 ID 计算，不按坐标拼接，也不涉及转辙方向、进路或锁闭。一个 `junction` 可包含多个节点，地图标记数不等于设备数。

## 列车采集 v1

[列车采集步骤](../luas/CRNCollector/README.md#列车采集) · [逐行 JSON Schema，Draft 7](train-capture-v1.schema.json)

UTF-8 JSON Lines，独立的 `crn.train.capture`，不混入线路文件。首行 `manifest`、每节一行 `car` 后跟该节零至多条 `door`、`skeletal`，最后一行 `summary`。缺值省略，不以零或其他车辆替代。最多 32 节，每节每类查询最多 96 个组件。超过整列上限拒绝采集，超过单类上限跳过该类并报告。

| `kind` | 关键字段 | 含义 |
| --- | --- | --- |
| `manifest` | `schemaVersion`, `world`, `capturedAtUtc`, `scope`, `order`, `carCount`, `seatCarIndex` | v1；`driver` 来源；`GetFormation(2)` 的 `FrontToBack` 顺序。司机所在车不必是第 1 节。 |
| `car` | `carIndex`, `definition`, `definitionSource`, `mount`, `definitionVersion`, `modelClass`, `viewClass`, `viewAsset` | 唯一车序从 1 起；`CreatedFromPtr` 直接定义优先，其次 `CreatedFrom` 软路径。`mount` 取 RVD 路径首段，不是 DLC 授权或完整依赖列表。`definitionVersion` 是 RVD 的版本读数，不是 CRN 修订。运行时模型、视图类与 RVD 声明的视图软路径分开保留。 |
| `car` 几何 | `couplerLengthRaw`, `approximateLengthRaw`, `previousOriginDistanceCm`, `reverseEstimated` | 两个原始长度分别来自 `GetLengthBetweenCouplers()` 和 RVD 的 `GetApproximateLength()`，单位待实机标定。除首车外记录相邻视图原点三维直线距离（厘米），不是沿轨距离。 |
| `door` | `carIndex`, `name`, `class`, `sideRaw`, `typeRaw` | 模型 Actor 上的门组件。仅对 `RailVehicleDoorComponent` 读取侧别和用途。按当前 SDK，侧别 0 到 5 依次为左、右、前、后、上、下，用途 0 到 2 为员工、乘客、货物。保留原始枚举，未知值不猜。 |
| `skeletal` | `carIndex`, `name`, `mesh`, `animClass` | 视图 Actor 的骨骼组件，按可读性记录网格路径、当前动画实例的类（不可用时尝试组件的 `AnimClass`）。不遍历动画属性，不包含门开度。 |
| `summary` | `counts`, `carsWithDefinition`, `carsWithView`, `animatedComponents`, `issues` | 三类实际行数、有定义路径的车节数、有运行时视图类的车节数、有动画类的组件数、按原因累计的缺项次数。 |

`reverseEstimated` 使用同一游戏线程批次中车体前向与指向编组前方的相邻原点连线点积估算；单车、缺相邻位姿或绝对方向余弦不足 0.8 时可省略，不等于读取了原生 `bFlipped`。不导出位置或速度。门组件名仅供标定，不能把枚举顺序、车序、对象地址或组件名直接当作跨编组网络 ID，反装车不重排模型本地门位。

逐行 Schema 之外，还要检查唯一首尾、`carIndex` 连续且等于所在车节、`seatCarIndex` 在有效范围内、`carCount` 与实际车节及末行计数匹配，并重算覆盖率。相同 RVD 可以重复出现。`missingDefinition`、`missingViewClass`、`missingPose`、`missingCouplerLength`、`unknownOrientation`、`missingOriginDistance`、`noDoorComponents`、`noSkeletalComponents`、`noAnimationClasses`、`componentList`、`componentRead` 均为诊断；零门组件并不证明物理上没有门。`PARTIAL` 仍可用于定位缺项，`.part` 不可用。

### 列车样本校验

[离线校验器](validate-train.cjs)只读完成的 `.jsonl`，可一次核查多份。使用 Node.js 22 及 Ajv 8；已安装地图依赖时直接复用，首次可在 `client/map` 目录执行 `npm ci`。回到仓库根目录运行，文件名替换为本地样本：

```powershell
node protocols/validate-train.cjs datas/crn-train-20270102T032842Z-001.jsonl datas/crn-train-20270102T032936Z-001.jsonl
node --test protocols/validate-train.test.cjs
```

第二条使用 `texlua` 运行仓库内的模拟编组，不依赖游戏或实机样本。校验器对缺尾、重复清单、不连续车序、错误组件归属、挂载目录与定义不符、计数或覆盖率不一致返回非零退出码。`PASS` 表示文件结构通过且采集器没有报告缺项；`PARTIAL` 表示结构通过但 `issues` 非空，仍可分析。可选字段并不保证全部存在。校验器不会加载游戏资源。

- `counts.door` 保留原始组件行数。`railVehicleDoorComponents` 只数类路径精确匹配的门组件，`managerCandidates` 按名称及类后缀独立统计；其他类留在 `otherDoorRecords`。`passengerSideCandidates` 为精确门类中用途为乘客、侧别为左或右的候选；左右是车体本地侧别，不随反装互换。不能据此认定门板或动画通道数。
- `matchingViews` 统计声明与运行时视图类路径均存在且相同的车节。`halfSumMinusMeasuredCmIfMetres` 是假设 `couplerLengthRaw` 单位为米时，相邻两车长度半和减去实测原点距的厘米差；缺任一读数则不计算。这里只比较假设，不能拿半和直接拼接车体，也不把误差当作文件损坏。

## 发布目录草案

以下是后续预共享的边界，**不是采集器的输出字段**：

- 线路包以 `routeId + revision` 选择。按游戏版本整理多点样本，核查冲突、缺失引用、信号锚点和道岔档位与分支关系，确认后才分配发布版本。运行时传设施引用和状态，不重发曲线、信号名称、道岔端口定义。
- 车型库独立于线路，以单节车辆的 `vehicleId + revision` 选择。建议记录 `schemaVersion`、`content.plugin`、`content.definition`（本机 RVD 入口）、`geometry.frontCm/rearCm`、`animation.adapterId`、`animation.doorSlots`。门位是车型本地稳定字符串，编组另传车辆引用、顺序、反向和涂装标识。原始采集不代表已经标定前后端距和门位映射，发布版本尚未实现。
- 模型、纹理与动画资源由持有对应 DLC 的本机游戏解析。房间消息不能指定任意资源路径、Lua 脚本或 UE 属性。灯色、当前岔位、占用、列车位置和门开度是实时状态，不进入静态线路样本。