# neovim_pi

在 Neovim 右侧使用 pi 的项目面板。用户用 Vim 的编辑方式编写提示、添加上下文、回应 pi 的请求，全程无需进入 Terminal 模式。

## 目标形态

- 每个项目一个常驻 `pi --mode rpc` 进程，`:PiChat` 打开右侧面板。隐藏面板保留进程、布局和草稿。
- 上方普通缓冲区呈现会话，下方唯一的普通缓冲区编辑提示。
- 选区和当前文件路径可加入草稿，由用户决定何时发送。
- 模型、思考级别、权限、压缩、会话树及扩展交互沿用 pi 的 RPC 能力。
- 具体快捷键、布局和功能范围见 [交互设计](docs/interaction.md)。

## 架构铁律

**Neovim 负责窗口、缓冲区与原生输入。pi 的 RPC 进程负责 Agent 的全部能力。** 插件不启动嵌入式终端、不转发终端按键、不开输入套接字，也不加载插件专属 pi 扩展；这些旧路径已移除。

插件以项目目录为工作目录启动 `pi --mode rpc`，只通过标准输入输出的 JSONL 记录通信。模型认证、工具执行、会话存储与分支、扩展、skills、压缩和重试均由 pi 管理。插件只维护界面与交互所需的状态，不复制 pi 的会话数据。

标准输出只解析协议记录，stderr 单独呈现。命令响应按 id 关联，会话事件按类型分发。每个项目最多一个进程，旧进程的回包不得应用到新进程。参见 [架构决策](docs/adr/0002-rpc.md)。

## 输入与扩展

- 提示草稿在普通缓冲区编辑，提交是独立操作。沿用 pi 的 `/` 命令、`@` 文件引用和扩展命令语义。
- pi 请求选择、确认或文本时，用独立缓冲区承载，答复按请求 id 关联。通知、状态和组件不产生回包。
- 插件不加载自己的 pi 扩展，也不修改全局 pi 配置或 pi 源码。
- 用户自行配置原生补全或 blink.cmp，插件只提供统一的候选查询接口。

## 目录

```text
lua/neovimPi/         插件实现，模块路径即 require("neovimPi.*")
plugin/neovimPi.lua   命令注册与自动加载
doc/pi.txt      :help pi
tests/          面板、协议与真实 pi 的测试
```

## 开发

- 运行只要求 Neovim 0.10+ 和 PATH 中的 `pi` CLI；无需安装其他 Neovim 插件，测试的额外依赖见下条。
- 在仓库根目录运行以下测试。多数在附加 UI 的嵌入式 Neovim 中驱动插件，其余在本进程内接管 `jobstart`、嵌入离线 pi、加载本机 blink.cmp，或在 `/tmp` 隔离环境用真实 `vim.pack` 从仓库 HEAD 安装并覆盖当前工作区文件；全部在本地拦截模型请求，不依赖用户凭据，也不修改用户配置。`acceptance.lua` 是统一验收入口（RPC 重放 + 离线真实 pi），`packInstall.lua` 在 `/tmp` 隔离 XDG 环境里验收安装与四个公开命令。
  `tests/p1/run.lua` 用本地 RPC 替身重放分片、乱序与失败；`tests/p1/real.lua` 用离线 pi 加测试扩展接收提示；`tests/p1/projects.lua` 用两个隔离项目实测切换、隐藏、退出与崩溃重启；`tests/p1/isolation.lua` 重启后手动投递旧进程回调，断言新会话不受影响；`tests/p1/prompt.lua` 用真实按键覆盖多行编辑、确认与超时、中断和输入框恢复；`tests/p1/history.lua` 覆盖会话历史分类、分页与阅读位置、实时交错、重入与旧会话隔离；`tests/p1/markdown.lua` 在界面里覆盖 Markdown 块级样式、流式围栏收尾、宽窄重排、原文复制与降级；`tests/p1/folding.lua` 覆盖执行过程摘要、工具分组计数去重、层级展开与阅读位置；`tests/p1/tools.lua` 覆盖工具参数、执行中增量、最终结果、失败原因、并行乱序归位、编辑差异与窄窗截断；`tests/p1/status.lua` 覆盖面板状态栏的状态切换、缺失数据、窄窗与重启隔离；`tests/p1/flicker.lua` 在带 UI 的子进程里模拟用户的状态栏插件，逐帧读屏断言扩展状态、启动回包与窗口事件三类刷新都不会让全局底栏闪，并覆盖 laststatus 2 与 3 来回切换时只收回面板自己的值；`tests/p1/candidates.lua` 覆盖 @ 候选查询、接受替换、过期失效与路径/选区插入；`tests/p1/commands.lua` 覆盖命令发现、`/` 与 `/skill:` 过滤、过期响应和内置操作拦截；`tests/p1/realCommands.lua` 用离线 pi 加测试扩展验证发现与执行；`tests/p1/blink.lua` 验证 blink.cmp 候选源与原生接口语义一致，并实际加载本机 blink（未安装时打印 SKIP）；`tests/p1/dialog.lua`/`realDialog.lua` 覆盖 select/confirm 弹窗；`tests/p1/textDialog.lua`/`realText.lua` 覆盖输入与多行编辑；`tests/p1/extUi.lua`/`realUi.lua` 覆盖通知、状态、组件与编辑器写入；`tests/p1/picker.lua`/`realModel.lua` 覆盖模型与思考级别菜单；`tests/p1/sessions.lua`/`realSessions.lua` 覆盖会话、树、分支与压缩；`tests/p1/acceptance.lua` 是统一验收入口；`tests/p1/packInstall.lua` 在 `/tmp` 用真实 `vim.pack` 从仓库 HEAD 安装并覆盖工作区后跑面板验收；`tests/p1/stub.lua` 提供进程边界替身。

- `restart.lua` 需要 Neovim 0.13、Python 3 和 POSIX 伪终端，用真实 `:restart` 验证双窗、状态、草稿和会话恢复。
- 依赖：Neovim 0.10+（`vim.pack` 安装验收需要 0.12+）、PATH 中的 `pi`（离线测试用 `--offline --no-session --no-tools --no-mcp`）；`node` 用于 RPC 替身与离线扩展；`packInstall.lua` 还需要 `git`（只读克隆既有仓库 HEAD）与 `rsync`。
- 隔离边界：外层建议手动把 `HOME`/`XDG_*`/`PI_CODING_AGENT_DIR` 指到 `/tmp` 后再运行；RPC 替身用例在本进程接管 `jobstart`/包装 `pi`，不读环境；离线真实 pi 用例由 harness（`clear_env`）仅为 pi 子进程设置 `HOME` 与 `PI_CODING_AGENT_DIR`；`packInstall.lua` 为安装子进程显式设置 `HOME`/`XDG_*`/`PI_CODING_AGENT_DIR` 到 `/tmp` 的临时目录，并把当前工作区覆盖进隔离安装目录，不建临时 git 仓库也不提交。所有用例都不读用户凭据、不调用模型、不写用户配置、锁文件或插件目录。`blink.lua` 的集成检查读取当前 `HOME` 下的 blink.cmp，隔离 `HOME` 时打印 SKIP。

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
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/flicker.lua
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
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/restart.lua
```

## 路线

RPC 迁移的剩余工作按 [epic #1](https://github.com/cmz488/neovim_pi/issues/1) 的子任务推进，不再维护第二套前端。

## 参考

`Hex4C59/pi.nvim` 采用 RPC 路线，`carderne/pi-nvim` 演示扩展开 unix socket 的另一种接法，`yanralapdy/pi.nvim` 是终端内嵌的省事做法。读它们的解法取舍，代码自己写。

## Agent skills

### Issue tracker

Issues live in the GitHub repo `cmz488/neovim_pi`, driven by the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five canonical triage roles, each label string equal to its role name. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
