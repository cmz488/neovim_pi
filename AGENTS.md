# neovim_pi

在 Neovim 右侧使用 pi 的项目面板。用户用 Vim 的编辑方式编写提示、添加上下文、回应 pi 的请求，全程无需进入 Terminal 模式。

## 目标形态

- 每个项目一个常驻 `pi --mode rpc` 进程，`:PiChat` 打开右侧面板。隐藏面板保留进程、布局和草稿。
- 上方普通缓冲区呈现会话，下方唯一的普通缓冲区编辑提示。
- 选区和当前文件路径可加入草稿，由用户决定何时发送。
- 模型、思考级别、权限、压缩、会话树及扩展交互沿用 pi 的 RPC 能力。
- 具体快捷键、布局和功能范围见 [交互设计](docs/interaction.md)。

## 架构铁律

**Neovim 负责窗口、缓冲区与原生输入。pi 的 RPC 进程负责 Agent 的全部能力。**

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

- 运行只要求 Neovim 0.10+ 和 PATH 中的 `pi` CLI。无需安装其他 Neovim 插件。
- 在仓库根目录运行以下两组测试。两者都在附加 UI 的嵌入式 Neovim 中驱动插件，在本地拦截模型请求，不依赖用户凭据。
  `tests/p1/run.lua` 用本地 RPC 替身重放分片、乱序与失败；`tests/p1/real.lua` 用离线 pi 加测试扩展接收提示。

```sh
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/run.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/real.lua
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
