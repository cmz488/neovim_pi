# neovim_pi

在 Neovim 右侧使用 pi 的项目面板。上方显示提示和回复正文，下方用普通缓冲区编辑提示，发送、隐藏和退出都无需进入 Terminal 模式。

## 安装

1. 安装 [pi CLI](https://pi.dev/)，在终端中运行 `pi` 完成模型配置。确保 Neovim 也能找到 `pi`，可用 `:echo exepath('pi')` 检查。
2. 运行需要 Neovim 0.10 及以上；用 `vim.pack` 安装需要 0.12 及以上。

   ```lua
   vim.pack.add({ "https://github.com/cmz488/neovim_pi" })
   ```

   远端安装得到的是已发布版本。要验证当前工作区里尚未推送的改动，可用本地路径安装 HEAD，再把未提交的 `lua`/`plugin`/`doc` 同步进隔离的安装目录；安装验收就是这么做的：

   ```lua
   vim.pack.add({ { src = "/path/to/neovim-pi", name = "neovim-pi" } }, { load = function() end })
   -- 同步工作区改动后，用 :packadd neovim-pi 走正常加载
   ```

3. 重启 Neovim，执行 `:PiChat`。

插件通过 `pi --mode rpc` 与项目进程通信。它不加载自己的 pi 扩展，也不修改你的 pi 配置，无需调用 `setup()`。已在 macOS、Neovim 0.13.0 和 pi 1.8.0 上验证。

### 面板外观

默认使用 pi-tidy 风格的上下横线和 Unicode 图标。可选配置示例见下方。使用 Nerd Font 图标时，请为终端选择对应字体。

```lua
require("neovimPi").setup({
  style = "rounded",
  icons = "nerd",
  renderLatex = true,
  highlights = { PiUser = { fg = "#7cc4ff", bold = true } },
})
```

默认跟随 Neovim 的 `background`，也可在 `setup` 中指定 `theme = "dark"` 或 `theme = "light"`。将 `style` 设为 `rails`、`icons` 设为 `unicode` 可恢复默认样式。圆角框在窄窗下简化，带竖边的正文按可用列宽折行。单击过程标题或按回车、Tab 切换折叠。失败原因和写入差异默认可见。

行内公式用 `$x^2$`，独立公式用 `$$\frac{a}{b}$$`。公式以 Unicode 排版，可用 `renderLatex = false` 关闭。表格单元格也支持公式，矩阵按多行展示。`:PiCopy` 复制回复原文。

## 从旧终端版升级

早期版本在面板里嵌入交互式 pi 终端，用 TypeScript 扩展同步输入框，并转发按键与套接字。当前版本已移除这些路径：不再启动嵌入式终端，不加载插件专属 pi 扩展，不开输入套接字，也不转发终端按键。安装方式与 `init.lua` 的一行 `vim.pack.add` 不变，没有 `setup()` 选项需要迁移；旧终端缓冲区不再使用，草稿、会话与模型仍由 pi 管理。

## 使用

在下方输入框按 `i` 开始输入。按 `Enter` 发送，`Shift+Enter` 换行，`Esc` 返回普通模式，`Ctrl+C` 或 `:PiAbort` 中断当前任务。若终端不能区分两种回车，可在普通模式下用 `o` 或 `O` 换行。

| 命令 | 操作 |
| --- | --- |
| `:PiChat` | 聚焦当前项目的输入框，跨标签页复用已有面板 |
| `:PiHide` | 隐藏面板，保留进程、宽度和草稿 |
| `:PiToggle` | 显示或隐藏面板 |
| `:PiAbort` | 中断当前项目的任务 |
| `:PiOlder` | 往前多读一页会话历史 |
| `:PiCopy` | 复制输出区原文 Markdown 到当前寄存器 |
| `:PiAddFile` | 把当前文件路径插入草稿（不读取文件、不发送） |
| `:PiAddSelection` | 把视觉选区或指定行插入草稿（不发送） |
| `:PiDialog` | 打开 pi 的待处理弹窗（面板隐藏时也能回应） |
| `:PiQuit` | 结束当前项目的进程并丢弃草稿 |

每个项目对应一个 pi 进程，切换项目时先收起其他项目的面板，各自的对话、宽度和草稿保留。插件优先使用当前文件所在的 Git 仓库根目录，找不到时使用当前工作目录。

执行过程默认折成一行摘要（`▸ 过程 · 3 次工具 · 读取 2 命令 1 · 工具累计 1.1s · 等待输入`），正文始终显示。一轮从第一条助手消息到 `agent_settled` 合并成一个摘要，多次工具调用不拆分；只有连续的同名工具才合成一组，中间夹思考就另起一组。进程崩溃或重启时旧轮收口，旧摘要保留，新轮独立计数；耗时缺失就不写。在输出区把光标放在摘要、工具组、单次调用或思考行上按 `Enter` 或 `Tab` 逐层展开：单次调用三次循环收起 → 预览 → 全部，显示实际参数、执行中输出、最终输出与失败原因；预览截断，全部内容靠窗口软折行显示长行。编辑工具只在 pi 返回差异时按 `+`/`-` 展示增删，插件不计算差异也不调用 Git；迟到分片不会改写终态。思考内容只来自 pi 提供的 thinking 块。

## 扩展弹窗

pi 的扩展用 `ctx.ui.select` 和 `ctx.ui.confirm` 提问时，面板中间弹出独立浮窗，显示标题与全部选项或消息。选择框用 `j`/`k` 或方向键移动、`<CR>` 确认，`1`–`9` 直选；确认框用 `y` 确认、`n` 拒绝、`<CR>` 等同确认。答复把选项原文或布尔值交回 pi，按会话与请求 `id` 对应，每个请求只答复一次。

`q`、`<Esc>` 或直接 `:close` 关闭浮窗按取消处理，扩展收到 `undefined`（确认框收到 `false`）。连续到达的请求排队，一次只显示一个，答复后自动出现下一个。请求带 `timeout` 时由 pi 收尾，插件只撤掉过期浮窗、不再答复：期限从收到请求起算，排队、隐藏与历史载入都不重置，过期的排队请求在轮到它时直接跳过；写出答复前再按单调时钟复核一次，计时器尚未调度也不会答复过期请求，过期只收尾一次并推进下一题。扩展请求独立于历史队列与历史去重，同一进程内按请求 ID 去重，正在展示、排队、已答复与已超时的重复请求都只处理一次；进程重启后 ID 可以复用。进程退出、重启或切换会话都会撤销旧浮窗，迟到的按键不会落到下一个请求上。面板隐藏时浮窗自动收起并提示待处理请求，执行 `:PiDialog` 重新打开；答复后焦点、光标与草稿回到原处。

## 输入与编辑

`input` 用独立浮窗显示标题与占位提示，打开后按 `i` 输入、回车提交；提交空内容返回空字符串，`Esc` 或 `Ctrl+C` 取消则返回取消，两者语义不同。`editor` 把预填文字原样放进缓冲区，中文与换行都保留，用普通 Vim 操作编辑，回车照常换行不提交，`Ctrl+S` 才提交全文，`Esc` 取消。两者都不改动提示草稿。

问答沿用弹窗的请求隔离：按请求 ID 去重、连续问答排队逐个展示、期限从收到请求起算，隐藏面板后输入的内容在 `:PiDialog` 重新打开时保留；进程退出或请求到期时窗口随之撤销，不留下悬挂的答复。答复后焦点与光标回到打开前的位置。浮窗缓冲区绑定发起请求的项目，`:cd` 到别的仓库后从浮窗执行 `:PiHide`、`:PiQuit` 仍作用在那个项目上，不会误伤当前目录的会话；占位提示只在内容确实为空时显示，重开已有文字的输入不会被遮挡。

## 扩展通知与状态

pi 扩展发来的非对话请求按协议处理，都不发回包。`notify` 以 `[通知]`、`[警告]`、`[扩展错误]` 前缀写进输出区；`setStatus` 按 key 更新面板状态栏，缺省文本即清除，同一个 key 只保留最新值；`setWidget` 按 key 在提示草稿上方或下方挂文本组件，保留 `aboveEditor`/`belowEditor` 位置，同 key 更新替换、缺省或空列表即撤销，组件是虚拟行、不进缓冲区，下方组件随草稿增删行与重写跟着移动；`setTitle` 更新输出区状态栏上的标题，空串清除。

`set_editor_text` 只在草稿为空时写入，光标落到末尾；草稿已有内容时原样保留并提示“草稿非空已保留”，绝不自动发送。所有更新都不切换焦点，扩展状态按项目各自记账，进程退出时状态、组件与标题清空，输出区里的历史通知保留。

## 重启恢复

Neovim 0.13 执行 `:restart` 时，插件会重建当前标签页可见的项目面板，恢复宽度、草稿和光标。原会话文件可读时会请求 pi 切回该会话。隐藏的面板保持隐藏，`:restart!` 跳过恢复。

交接数据通过临时环境变量传递。编码后超过 60,000 字节时会提示并跳过草稿和光标。重启前请另存长草稿。

## 状态栏

使用全局状态栏或隐藏状态栏时（laststatus=3 或 0），会话信息显示在输入框顶栏。其他情况下显示在输入框底栏。全局状态栏按当前窗口的局部 `statusline` 取值，那一条由用户的状态栏插件（如 lualine 的 globalstatus）持有：面板不写它，只收回自己写过的值，laststatus 在 2 与 3 之间来回切换也不覆盖第三方内容；输出区标题此时写在输出区顶栏，没有标题时不占行，因此反复的状态刷新不会让全局底栏闪。面板显示会话状态（读取状态 / 空闲 / 生成中 / 等待输入 / 异常退出）以及 pi 返回的模型、思考级别和上下文占用。缺失的数据不显示、不推算；运行状态只由事件与命令结果驱动（`handled` 不算生成中，拒绝/写失败/超时也不停留）。快照按字段生效：即使 `agent_start` 或思考变化先到，后到的首次 `get_state` 仍补模型与会话标识并按 `isStreaming` 决定刚开始的运行状态，但不会把生成中退回空闲；思考事件只更新思考版本，不阻止 `started` 确认推进运行阶段，也不会被更早的快照覆盖；`settled` 之后迟到的确认、旧进程/旧代次与更早的快照都不能倒退状态或覆盖较新的值。菜单初查、切换确认与后台刷新统一在发起时取号，回包乱序时以较晚发起的一次为准：旧回包不会覆盖新模型，菜单仍可继续选、不误报切换、不丢草稿；首次菜单查询的 `isStreaming` 同样能决定刚连上时的运行状态。滚动输出区时会话信息保持可见，扩展状态与标题会清除 ANSI 控制码。窗口变窄时先隐藏扩展状态，再缩短模型名和上下文用量。空间仍不足时，依次隐藏上下文、思考级别和模型名。

## 文件候选

在草稿里输入 `@` 可得到项目文件与目录候选，支持目录前缀、中文与带空格路径，不需要安装 blink.cmp。插件只提供统一查询接口 `vim.b[buf].pi_candidates(prefix)` 和可选的 `omnifunc`，不占用补全按键，也不替换用户已配置的 `omnifunc`。`@` 后的说明文字不算引用，带空格路径整段保留，候选先过滤再限制数量。接受候选只替换光标处的引用；在引用里移动光标、取消或切换项目后旧结果失效，不能再写入。原生补全用 `<C-x><C-o>`，`<C-y>` 接受、`<C-e>` 取消。`:PiAddFile` 只插路径、不读文件也不发送，`:PiAddSelection` 插入最近视觉选区的原文。

## 命令候选

在草稿行首输入 `/` 即可补全 `/model`、`/thinking`、`/new`、`/resume`、`/session`、`/tree`、`/fork`、`/clone` 和 `/compact`。内置命令标记为 `builtin`，同名时优先。扩展命令、提示模板和技能来自 pi 的 `get_commands`，换会话或重启后重新获取。`/` 列出全部、`/fi` 按前缀过滤、`/skill:` 只列技能（技能名不重复加前缀）。原生补全要求光标停在命令词或文件引用末尾，blink.cmp 支持在词中替换整词。接受命令候选只替换命令名，已有空白时逐字节保留参数、无分隔符时才补空格；内置操作按完整命令词识别，`/model:inspect`、`/new/path` 不算内置。接受候选只把 `/命令名 ` 写进草稿，发送时保留参数由 pi 展开。`/model`、`/thinking`、`/new`、`/resume`、`/tree`、`/fork`、`/clone`、`/compact` 已接到 RPC 或原生菜单，命令本身不发给模型；其它内置操作（如 `/login`、`/mcp`）仍会提示需要在 pi 界面里执行，不当作聊天内容发送。

## 模型与思考级别

在提示草稿里提交 `/model` 或 `/thinking` 会打开原生选择菜单（`vim.ui.select`），命令本身不发给模型。草稿在菜单期间保持原样：取消、查询失败、缺少可用值或切换失败时原文与光标都还在；切换成功只去掉命令所在那一行，后面的正文保留，光标按当前编辑位置上移一行；菜单期间继续输入的内容也不会被迟到回调覆盖。菜单内容全部来自 pi 的 `get_state` 与 `get_available_models`/`get_available_thinking_levels`，标题显示当前值，当前项带 `•` 与“当前”标记，插件不另存模型或思考配置。当前项按最新有效的 provider/id 与思考级别判断：菜单显示后收到后台状态更新时，标记与选择判断都用更新后的值，选真正的当前项不会重复切换，选旧快照里的“当前项”仍会发恰好一次切换，且在确认前保留命令行草稿。

选择后按实际发起的 `set_model`/`set_thinking_level` 执行，再读一次 `get_state`：只有 pi 报告的实际值与请求一致才在输出区写 `[模型]`/`[思考]` 已切换，状态栏同步更新；取消、切换失败或状态不一致分别给出取消、错误与原值提示，不误报成功。每次打开都重新向 pi 取选项，换模型或换会话后能力变化如实反映；pi 没有返回可选值或缺少对应接口时只说明限制，不弹菜单。

## 会话管理

在提示草稿里提交 `/new`、`/resume`（或 `/session`）、`/tree`、`/fork`、`/clone`、`/compact` 会打开原生选择菜单或直接执行对应 RPC，命令本身不发给模型。`/new` 新建会话，`/resume` 列出当前会话文件同目录里的其它会话并切换，`/tree` 读取 `get_tree` 按缩进展示会话树并标记当前分支，`/fork` 列出可分支的用户消息，`/clone` 克隆当前分支，`/compact` 压缩上下文（命令行后面的文字作为自定义说明）。

成功后会重读会话：清空可见内容，重新取状态、命令与历史，旧请求与迟到回包都作废。取消、失败、能力缺失时保留原会话与草稿：菜单期间草稿原文不动，取消或失败恢复光标，成功只去掉命令行、保留后面的正文。能力以宿主为准：没有落盘会话（`--no-session`）时 `/resume` 说明无法列出；该版本没有树导航 RPC 时 `/tree` 先说明不支持导航并询问是否从用户消息 fork 分支，取消不会创建分支，其它节点只说明限制；未知命令一律提示不支持，不发送成提示。会话数据与文件由 pi 管理，插件只读会话文件头来列出已保存会话。切换或新建后旧菜单、旧状态快照与旧历史回包都按会话代次作废，`get_state` 返回的 `sessionId`/`sessionFile` 会保存到会话并同步到提示缓冲区变量。

## 协议限制

扩展界面按 RPC 协议分成两类处理：`select`、`confirm`、`input`、`editor` 用独立浮窗等待回答；`notify`、`setStatus`、`setWidget`（字符串行）、`setTitle`、`set_editor_text` 只更新面板，不回包。RPC 模式没有 `ctx.ui.custom()` 所需的直接终端 UI，插件也不渲染自定义组件，因此 `custom()` 返回空、组件不显示；`setFooter`、`setHeader`、`setWidget` 的组件工厂、`setWorkingMessage`/`setWorkingVisible`/`setWorkingIndicator` 与粘贴折叠同样不退化为面板控件。需要的扩展请用文本对话框或字符串组件表达。

会话管理以 pi 1.8 的 RPC 能力为准：没有列出会话的 RPC，`/resume` 读取当前会话文件同目录的文件头；没有树导航 RPC，`/tree` 对用户消息先确认再 `fork` 分支。菜单统一走 `vim.ui.select`，外观取决于用户自己安装的 picker。模型认证、工具执行、会话存储、权限与压缩仍由 pi 负责，插件不保存第二套配置。

## 补全接入

没装 blink.cmp 时用原生接口：提示草稿里 `<C-x><C-o>` 触发、`<C-y>` 接受、`<C-e>` 取消。装了 blink.cmp 可以把 `neovimPi.blink` 注册成源：

```lua
sources = {
  default = { "pi", "path", "buffer" },
  providers = { pi = { name = "Pi", module = "neovimPi.blink" } },
}
```

源只在提示草稿启用，不改 blink 的按键与其他源；显示与接受键由用户的 blink 配置决定。源兼容 blink v2（`pos.row` 从 0 起）与旧版 `cursor`（从 1 起），候选标记双向不完整，退格后也会重新查询。两种方式共用同一份查询与替换范围，接受后草稿一致且不自动发送。

## 输出区

打开面板时读取 pi 的会话历史，先显示最近一页，`:PiOlder` 往前多读一页并保持阅读位置。思考以 `[思考]` 开头，工具调用以 `[工具]` 开头，工具结果以 `[结果]` 开头。用户提示和助手回复用独立标题区分，回复正文按 Markdown 渲染：标题、列表、引用、表格和围栏代码块各带高亮，正文不含终端控制符；表格按窗口宽度重排，段落交给 `wrap` 折行，缩放窗口后自动重排。渲染不可用时退回可读正文。`:PiCopy` 只复制一条回复的原文：光标在输出区取光标所在回复，在输入区取最近回复，保留围栏与空行，不含折行填充、装饰线与颜色控制符；只有思考与工具调用的过程回复会被跳过：输出区只在光标之前找正文，之前没有就不复制、寄存器不变；输入区取全会话最近正文。命令失败以 `[错误]` 开头，stderr 日志以 `[stderr]` 开头，中断成功以 `[中断]` 开头，进程退出以 `[退出]` 开头。草稿只在请求确认且未再编辑时清空：发送失败、等待确认超时或发送后继续输入都会保留当前文字。输入框被 `:close`、`:bdelete`、`:bwipeout` 单独关掉后只恢复一个输入框，草稿与光标回到原处；主动隐藏或退出不重建。更多说明见 `:help neovim_pi`。

## 当前范围

当前覆盖提示草稿与文件、命令候选，流式 Markdown 正文，执行过程折叠与工具结果，会话历史分页与会话管理（新建、恢复、树、分支、克隆、压缩），状态栏，模型与思考级别切换，扩展的 `select`、`confirm`、`input`、`editor` 弹窗，以及通知、状态、文本组件、标题与编辑器写入。

尚未实现：扩展自定义组件（`custom()`）、组件工厂式 `setWidget`、`setFooter`/`setHeader` 与工作指示器；树导航依赖 pi 的 RPC，pi 1.8 没有该命令时对用户消息回退 `fork`。模型认证、工具执行、权限、会话存储、skills 和压缩由 pi 负责。

## 测试

在仓库根目录运行以下命令。所有测试都在本地拦截模型请求，不需要凭据，也不读写用户配置。依赖 Neovim 0.10+（`vim.pack` 安装验收需要 0.12+）、PATH 中的 `pi` 与 `node`；`packInstall.lua` 另需 `git`（只读克隆既有仓库 HEAD）和 `rsync`。隔离分四层，不是每个用例内建：一，外层手动隔离——建议运行前把 `HOME`、`XDG_*`、`PI_CODING_AGENT_DIR` 指到 `/tmp` 的临时目录；二，RPC 替身用例在本进程接管 `jobstart` 或包装 `pi`，不读环境变量；三，离线真实 pi 的用例由 harness 用 `clear_env` 给 pi 子进程显式设置 `HOME` 与 `PI_CODING_AGENT_DIR`；四，`packInstall.lua` 给安装子进程显式设置 `HOME`/`XDG_*`/`PI_CODING_AGENT_DIR` 到 `/tmp`，并只在隔离安装目录覆盖 `lua`/`plugin`/`doc`，不建临时 git 仓库、不提交。`blink.lua` 的集成检查读取当前 `HOME` 下的 blink.cmp，隔离 `HOME` 时打印 SKIP。`acceptance.lua` 是统一验收入口：先用可重放的 RPC 替身跑公开命令、历史、折叠、状态栏、弹窗与项目隔离，再嵌入离线真实 pi 跑命令、模板、技能、文件候选和连续问答。`packInstall.lua` 在 `/tmp` 的隔离 XDG/HOME 里用真实 `vim.pack` 从既有仓库 HEAD 安装（自定义 `load` 先不加载），把当前未提交的 `lua`/`plugin`/`doc` 覆盖到隔离安装目录后再用 `:packadd` 正常加载，跑历史、折叠、弹窗、草稿与项目隔离验收；需要 `rsync`、`node` 与 PATH 中的 `pi`，不建临时 git 仓库、不提交，也不修改用户配置。

```sh
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/run.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/real.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/projects.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/isolation.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/prompt.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/history.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/markdown.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/latex.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/messageView.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/theme.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/folding.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/tools.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/status.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/candidates.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/commands.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/realCommands.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/blink.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/dialog.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/realDialog.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/textDialog.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/realText.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/extUi.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/realUi.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/picker.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/realModel.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/sessions.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/realSessions.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/acceptance.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/packInstall.lua
```

`tests/p1/run.lua` 用本地 RPC 替身重放跨分片记录、同批多条记录、CRLF、乱序响应、命令失败和 stderr。`tests/p1/real.lua` 启动离线的真实 pi，用测试扩展记录收到的提示。`tests/p1/projects.lua` 用两个隔离项目检查根目录选择、进程复用、切换与隐藏、退出清理和崩溃重启。`tests/p1/isolation.lua` 捕获 `jobstart` 的回调，重启后手动投递旧进程的 stdout、stderr 与退出回调，断言新会话不受影响。`tests/p1/prompt.lua` 用真实按键覆盖多行中文编辑与发送、延迟确认、确认超时、失败重试、中断，以及 `:close`、`:bdelete`、`:bwipeout` 之后的输入框恢复。`tests/p1/history.lua` 用会话历史替身覆盖空历史、多页翻页与阅读位置、实时交错、重开重入、旧会话隔离和读取超时。`tests/p1/markdown.lua` 在界面里覆盖标题、列表、引用、表格、流式围栏收尾、宽窄重排、原文复制和渲染降级。`tests/p1/folding.lua` 在界面里覆盖无工具、多组工具、并发与重试去重、失败、思考展开以及向上阅读时新输出不抢位置。`tests/p1/tools.lua` 覆盖工具参数、执行中增量、最终输出、失败原因、并行乱序归位、编辑差异与窄窗截断，并断言全程不触发 Git。`tests/p1/status.lua` 覆盖状态栏的初始未知、真实模型与上下文、缺失数据、状态切换、窄窗、隐藏重开、滚动与重启隔离。`tests/p1/candidates.lua` 在隔离项目里覆盖 `@` 查询、目录前缀、中文与空格路径、接受替换、过期结果、多行发送载荷、路径与选区插入以及补全按键不被占用。`tests/p1/commands.lua` 覆盖命令发现、来源与描述、`/` 与 `/skill:` 过滤、空列表、过期响应、中文参数与内置操作拦截。`tests/p1/realCommands.lua` 用离线 pi 加测试扩展验证命令发现与执行。`tests/p1/blink.lua` 验证候选源与原生接口共用查询和替换范围，并在本机安装的 blink.cmp 上实际注册源、走它的 provider 包装。`tests/p1/dialog.lua` 用 RPC 替身重放扩展弹窗：选择与确认的键盘应答、取消、排队、超时、断线与历史载入期补放。`tests/p1/realDialog.lua` 用离线 pi 加测试扩展走完整的 `select`/`confirm` 往返。`tests/p1/textDialog.lua` 覆盖输入框与编辑器的标题、占位、空值、取消、普通换行、排队、隐藏重开、超时与草稿恢复；`tests/p1/realText.lua` 用离线 pi 的测试扩展跑选择、单行输入与多行编辑的连续问答。`tests/p1/extUi.lua` 覆盖通知前缀、状态按键更新与清除、组件上下位置与撤销、标题替换、编辑器写入的草稿保护、项目隔离与退出清理；`tests/p1/realUi.lua` 用离线 pi 的测试扩展验证通知、状态、组件、标题与空/非空草稿下的编辑器写入及其焦点。`tests/p1/picker.lua` 用 RPC 替身覆盖 /model 与 /thinking 的菜单内容、当前值、取消、失败、状态不一致、缺失能力、能力刷新与旧会话隔离；`tests/p1/realModel.lua` 用离线 pi 和真实 `vim.ui.select` 菜单验证思考级别选择、取消与模型列表缺失时的限制提示。`tests/p1/sessions.lua` 用隔离的会话文件与可控回包覆盖新建、恢复、树、fork、clone、压缩的选择、取消、失败、降级和旧会话隔离；`tests/p1/realSessions.lua` 用离线 pi 验证会话命令的宿主能力与降级提示。`tests/p1/acceptance.lua` 在真实 Neovim 界面里串起 RPC 重放与离线真实 pi 的完整流程；`tests/p1/packInstall.lua` 在隔离环境用 `vim.pack` 安装工作区快照并验收四个公开命令、项目隔离、草稿、状态栏与弹窗。
