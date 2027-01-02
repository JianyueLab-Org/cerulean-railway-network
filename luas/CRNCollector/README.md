# CRN 线路与列车采集器

联测请看[驾驶员安装和验收](../../client/driver/README.md)。驾驶端连接后实时桥读取玩家与编组数据，并可按本机设置创建远端 BR406 外观；不是只读采集。连接时 `Ctrl+Shift+U` 授权识别自己的停车司机席，断开至少 4 秒、等待远端代理清理后再使用下列离线实验。

**Ctrl+Shift+F10** 采集当前世界已加载的轨道矢量瓦片、道岔和信号机。**Ctrl+Shift+Y** 采集当前驾驶席所属列车的静态元数据。两项任务互斥，均只读，不设置游戏状态、不加载额外资源、不联网。无需运行 CRN 服务端或 SignalDesk。文件不包含模型或贴图本身。

**Ctrl+Shift+O**（字母 O）是单独的 [BR406 外观实验](#br406-外观实验)，会请求本机 DLC 并临时创建可视对象，不是只读采集。默认不会自动运行。

## 安装

1. 退出游戏。使用已经能正常加载 Lua Mod 的 UE4SS，确认 `Mods/shared/UEHelpers/UEHelpers.lua` 存在。
2. 找到游戏的 `WindowsNoEditor/TS2Prototype/Binaries/Win64/ue4ss/Mods/`。把本目录的整个 `Scripts/` 放到该目录下的 `CRNCollector/Scripts/`，保留全部 Lua 文件并列，避免多套一层目录。开发联接已配置时无需重复复制。
3. 在 `Mods/mods.txt` 中为采集器单独添加一行 `CRNCollector : 1`。已有同名项则修改该项，不重复添加，不覆盖其他 Mod 配置。
4. 启动游戏，检查 UE4SS 控制台或 `ue4ss/UE4SS.log` 是否出现 `[CRN] Ready: Ctrl+Shift+F10` 和 `[CRN] Ready: Ctrl+Shift+Y` 两条提示。没有时先检查目录、启用项和 Lua 加载错误。

### Windows 开发联接

本机开发时只将 `Mods/CRNCollector/Scripts` 联接到仓库 `luas/CRNCollector/Scripts`，采集输出仍在游戏 Mod 目录。联接相当于第 2 步，仓库修改后无需复制；**已加载的 Lua 仍需完整重启游戏**。不要删除联接下的文件，操作会作用于仓库源码。

在仓库根目录使用 PowerShell，先退出游戏，设置 `$mod` 为实际 `CRNCollector` 目录。若已经是联接，不要重复操作。若为手动安装的普通 `Scripts` 目录，先将其改名为 `Scripts.before-crn-link` 保留备份，确认目标名未占用。然后执行：

```powershell
$source = (Resolve-Path '.\luas\CRNCollector\Scripts').Path
New-Item -ItemType Junction -Path (Join-Path $mod 'Scripts') -Target $source
Get-Item -LiteralPath (Join-Path $mod 'Scripts') | Format-List LinkType,Target
```

## 列车采集

1. 完整重启游戏，进入自由漫游或可丢弃场景。先使用原生菜单加载标准 BR422 单组，第二轮换 ICE 3M（BR406）单组。无需先采集线路或启动其他 Mod 的实验。优先停在直线段，等车辆加载稳定。
2. 坐在待采列车的司机位，保持全列静止，回到驾驶室视角，按一次 **Ctrl+Shift+Y**。不用开门，也不要切换座位、拍照模式、编组或场景。首次测试不使用重要存档，Lua 无法拦截所有游戏原生异常。
3. 先看 `[CRN] TRAIN FrontToBack cars=... seatCarIndex=...`，再看逐节的 `rvd`、`reverseEstimated`、`doors`、`skeletal`。标准四节和八节仅作对照，不是程序的节数限制。换车前等待 `TRAIN DONE`、`TRAIN PARTIAL` 或 `ERROR`。
4. 完成文件位于 `Mods/CRNCollector/crn-train-<UTC时间>-<序号>.jsonl`。首次每种车各一份即可，记录实际车型、节数和坐在哪一端。可选在另一端驾驶席再采一份，核对车序方向与间距。原始数据默认被 Git 忽略，工作区样本另放 `datas/`。

`DONE` 表示没有记录到已知诊断，不保证所有可选字段或动画绑定完整。`PARTIAL` 表示已完成文件但存在缺项，仍请保留。`definitions` 和 `views` 是成功读到 RVD、运行时视图类的车节数；`doors` 是模型门组件数，不等于可同步门数；`animated` 是读到动画类的骨骼组件数。详见[格式与诊断](../../protocols/README.md#列车采集-v1)。

`ERROR` 会中止，可能留下 `.part`，不得作为完成样本。未入座、乘客位、编组变化或仍在移动时先恢复条件。已坐在司机位却提示 `SeatRole` 异常，或某类数量全为零时，提供 `[CRN]` 日志和已有的 `summary`；不要尝试从附近其他车辆补齐。两种采集不能并行，提示 `Capture already running` 时等待当前任务完成。

## BR406 外观实验

目标是在没有 ICE 3M 原车的场景里，按实测车序、七段原点间距和估计安装方向摆放八节车。外观只使用游戏内已安装的 DLC：从每节 RVD 的视图类模板解析组件相对变换和材质，与样本的 20 个骨骼网格逐个核对。只生成引擎骨骼网格 Actor，不生成可驾驶列车，不模拟占用、运行或开门。独立静态部件、车号、灯光、运行时涂装、精确轮轨接触均不在本轮验收范围。

### 准备映射表

本机已有表时直接进行实测。重新生成时，退出游戏，使用 Node.js 22 和[列车样本校验](../../protocols/README.md#列车样本校验)所需的 Ajv 8。在仓库根目录运行以下命令，`$mod` 为上面设置的游戏 `Mods/CRNCollector` 目录，文件名按实际样本替换：

```powershell
node protocols/prepare-br406.cjs (Join-Path $mod 'crn-train-20270102T032936Z-001.jsonl')
```

[预处理器](../../protocols/prepare-br406.cjs)在输入文件旁生成 `crn-br406-preview-v1.tsv`。游戏读取的位置是 `Mods/CRNCollector/`，与 `Scripts/` 同级。表只含数据，不执行脚本；仅使用本机可信采集。不同内容的已有表不会被覆盖，需要换样本时先备份旧表。没有表不影响两个采集热键。

### 无原车实测

**只在可丢弃的自由漫游场景测试，不保存。** 完整重启 TSW7，在科隆至亚琛找一段至少一侧有约 225 米空闲的直轨，步行站在轨旁，保持位置不变。不需要入座、生成原车或使用其他 Mod。轨道查询不能保证选中预期股道或确认无占用。阻塞加载或引擎调用可能卡顿或闪退，Lua 不能捕获所有原生异常。

以下每一步都按一次 **Ctrl+Shift+O**，先看 `[CRN] BR406` 日志，不要连按：

1. `ARMED cars=8`：已检查表和本机车辆目录。尚未请求加载。
2. 在 15 秒内确认，看到 `REQUEST_RETURNED` 后等几秒。它只表示请求函数已返回，不代表资源已就绪。
3. 查询可加载性和附近轨道。若为 `WAITING`，稍后再查，不会重发请求。单个 `TRACK_REJECT` 后可能从另一个方向成功，以 `READY` 为准。
4. `READY` 后 20 秒内确认。按车节核对 `LOAD` 和 `MATCH` 后才尝试创建。预期 `CREATED cars=8 meshes=20 railSet=unchanged`；此处只比对创建前后枚举到的车辆组件集合，不代表画面正确。沿两侧查看，近端和远端车体原点距选中的轨道起点约 30 米和 204 米。检查头尾朝向、拼接间隙、轨面高度和内饰。
5. 再按一次请求清理，或等待约 120 秒自动请求。`CLEANUP_REQUESTED` 不是删除完成；等 `CLEARED`，并目视确认。`CLEANUP_UNCONFIRMED` 或 `LOCKED` 时退出并重启，不热重载。试验每次启动只允许一轮创建，不执行全局 DLC 释放，内容可能继续驻留。

若出现 `ERROR`，请保留从 `ARMED` 到首个错误的日志，尤其是最后一个 `LOAD`、组件名与路径。不要通过生成原车来补齐缺项。仅做离线演练时，传入上述实测样本生成的表运行 `texlua luas/tests/br406_preview.lua <表路径>`；不传路径时读取 `datas/crn-br406-preview-v1.tsv`。演练模拟了 DLC 和游戏线程，不验证实机显示。

## 第一轮实测：科隆至亚琛

1. 选择科隆至亚琛线路的自由漫游或可丢弃场景，建议从科隆站附近开始。等画面加载稳定，保持停车。首次测试不使用重要存档，Lua 无法拦截所有游戏原生异常。
2. 游戏窗口保持焦点，按一次 **Ctrl+Shift+F10**。看到 `[CRN] Scanning` 后保持在该场景，等待轨道、信号、实体和扳道器四阶段结束。采集中再次按键不会开启第二个任务。
3. `[CRN] DONE` 给出七类计数及文件路径。文件位于 `Mods/CRNCollector/`，名为 `crn-route-<UTC时间>-<序号>.jsonl`。每次采集独立落盘，不覆盖之前的文件。`DONE` 只说明本轮结束且读到了轨道，不表示全线覆盖或引用完整。
4. 建议在同一地点再采一次作为对照；有条件时在迪伦、亚琛附近分别采集，或重载线路后回到原地点复测。记录每个文件对应的地点、场景和游戏版本。不要直接拼接多个文件。
5. 将完成的文件放到仓库 `datas/` 下，保留 `crn-route-` 文件名前缀，便于后续本地检查。原始样本默认被 Git 忽略。结束后可在游戏退出时将启用项改为 `CRNCollector : 0`。

## 如何判断结果

- 首行 `manifest` 标明线路、采集时间和格式，末行 `summary` 列出计数、重复 ID、未解析引用和问题。参见[数据格式](../../protocols/README.md)。首次反馈优先提供这两行及 `[CRN]` 日志。
- `EMPTY` 表示没有成功导出轨道。若有候选但没有瓦片，检查 `outsideWorld` 和 `invalidActor`；`levelWorldMatch` 表示通过关卡归属，`routePackageMatch` 表示通过线路挂载目录推断，二者均是已接纳的对象。请附上首条路径与末行 `issues`。`ERROR`、换图或中途退出可能留下 `.jsonl.part`，不要改名当成完整样本。
- 有瓦片但无信号时核对 `signalWithoutOwner`、`signalOutsideTiles` 和 `NetworkSignalProperty`。`nodeJunctionFallback` 统计从节点补出的道岔数，`nodeJunctionRead` 表示该读取路径出错。
- `signal` 和 `signalModel`、`junction` 和 `lever` 不一定一一对应。数目不等不能直接认定采集失败。未加载分区、跨瓦片引用和读取失败都需要结合其他采样判断。
- 若采集影响帧率，先停留在原地等待。扫描每批最多处理 128 步，约 5 毫秒为批内软预算，无法中断单次引擎枚举或调用。

## 离线地图

本页仅用于开发阶段的线路数据核验，不是正式发布的客户端界面，不读取列车样本。

已经生成的 `datas/crn-map-*.html` 可以直接用浏览器打开，不需要游戏、服务器或网络。用“打开文件”切换到另一份完整的 JSONL，不会改写原件。搜索可使用信号编号、设备 ID、扳道器名称或至少四位轨段 ID 前缀。同号结果按 ID 区分。“校验”列出实体与逻辑信号平面偏差超过 1 米的记录，点击可查看两层位置。

首次从源码构建需安装 Node.js（已验证 22）及 npm。以下命令从仓库根目录开始，在 PowerShell 中执行，最后一行用自己的样本路径替换示例：

```powershell
Set-Location .\client\map
npm ci
npm test
npm run build -- ..\..\datas\crn-route-20270101T172654Z-001.jsonl
```

也可执行 `npm run build` 生成不内嵌样本的通用查看器。带样本的 HTML 包含整份原始采集数据，和原始 JSONL 一样仅保存在本地，默认被 Git 忽略。不要直接打开源码中的 HTML 模板。

科隆、迪伦、亚琛是按本次采集设置的近似取景点，不是从游戏取得的站台位置。“主线路概览”按共享端点最多的一组相连轨段的可见范围取景；“全部轨道”包括远端孤立段的范围。显示游戏地图隐藏的轨段和信号还需打开“地图隐藏项”。轨道总长为可绘轨段的长度之和，含平行股道、支线和隐藏轨段，不是两站间里程。符号颜色只区分设备类型。

## 离线检查

在仓库根目录执行 `texlua luas/tests/route_collector.lua` 和 `texlua luas/tests/train_collector.lua`。测试使用模拟 UE4SS 对象和内存文件，不接触游戏。换图和离席的 `ERROR` 是主动测试，最终应分别出现 `UE4SS entry OK` 和 `scene guards OK`。加 `--jsonl` 会把模拟记录与日志一起打印；列车测试也可加 `--partial-jsonl` 输出有缺项的样本。解析时仅取以 `{` 开头的行；游戏导出的文件不含控制台日志。