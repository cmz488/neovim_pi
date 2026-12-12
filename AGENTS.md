# neovim_pi

在 Neovim 右侧使用原生 pi TUI。用户用 Vim 的编辑方式编写提示、添加上下文、操作 pi 菜单，全程无需进入 Terminal 模式。

## 目标形态

- 每个项目一个常驻 pi 进程，`:PiChat` 打开右侧面板。隐藏面板保留进程、布局和草稿。
- 上方终端缓冲区展示 pi TUI，下方普通缓冲区编辑提示。隐藏 pi 自带的提示输入框。
- 选区和当前文件路径可加入草稿，由用户决定何时发送。
- 模型、思考级别、权限、压缩、会话树及扩展交互沿用 pi 的界面和行为。
- 具体快捷键、布局和功能范围见 [交互设计](docs/interaction.md)。

## 架构铁律

**Neovim 负责窗口管理、原生输入与交互桥接。pi InteractiveMode 负责 TUI 渲染和 Agent 的全部能力。**

在项目目录中启动交互式 `pi`，复用其主题、工具渲染和扩展菜单。模型认证、工具执行、会话存储与分支、扩展、skills、压缩和重试均由 pi 管理。插件只维护界面与交互所需的状态。

## 输入与扩展

- 插件启动时用 `pi --extension <扩展入口绝对路径>` 加载随插件分发的 TypeScript 扩展。保留用户已有扩展，不修改全局 pi 配置或 pi 源码。
- 普通缓冲区承载提示草稿，同步编辑与提交消息分开处理。沿用 pi 的 `/` 命令和 `@` 文件候选。
- pi 菜单接管交互时，由 Neovim 转发按键。菜单关闭后恢复草稿编辑。
- 优先使用 pi 已提供的扩展接口。涉及自定义编辑器和菜单的兼容性以实测为准，参见 [架构决策](docs/adr/0001-pi-tui.md)。

## 目录

```text
lua/neovimPi/         插件实现，模块路径即 require("neovimPi.*")
plugin/neovimPi.lua   命令注册与自动加载
extensions/     随插件分发的 TypeScript 输入桥接扩展
doc/pi.txt      :help pi
tests/          窗口、进程生命周期与输入桥接测试
```

## 开发

- 运行只要求 Neovim 0.10+ 和 PATH 中的 `pi` CLI。无需安装其他 Neovim 插件或手动注册 pi 扩展。
- 在仓库根目录运行以下两组测试。P0 检查底层交互能力，P1 通过真实 pi 进程检查插件。两者均在本地拦截测试输入，不调用模型。参见 [P0 技术验证](docs/p0.md)。

```sh
nvim --headless -i NONE -u tests/minimal.lua -l tests/p0/run.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/run.lua
```

## 开发顺序

| 阶段 | 交付与验证 |
| --- | --- |
| P0 | 按[原型验证清单](docs/interaction.md#原型验证)实测输入桥接和扩展兼容性，记录可复现的限制 |
| P1 | 实现右侧面板、项目进程和原生输入框，验证隐藏后重新打开仍能继续对话 |
| P2 | 实现快捷键、历史输入、选区和文件路径传递，验证添加上下文不会自动发送 |
| P3 | 接入 pi 的 `/` 和 `@` 候选菜单及扩展交互，验证选择、取消和焦点恢复 |
| P4 | 完成配置、回归测试和帮助文档，记录支持的版本与兼容性限制 |

## 参考

`Hex4C59/pi.nvim` 采用 RPC 路线，`carderne/pi-nvim` 演示扩展开 unix socket 的另一种接法，`yanralapdy/pi.nvim` 是终端内嵌的省事做法。读它们的解法取舍，代码自己写。

## Agent skills

### Issue tracker

Issues live in the GitHub repo `cmz488/neovim_pi`, driven by the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five canonical triage roles, each label string equal to its role name. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
