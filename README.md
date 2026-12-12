# neovim_pi

在 Neovim 右侧运行 pi 原生 TUI。上方显示对话和工具调用，下方用普通 Neovim 缓冲区编辑提示。输入、发送和操作菜单都无需进入 Terminal 模式。

## 安装

1. 安装 [pi CLI](https://pi.dev/)，在终端中运行 `pi` 完成模型配置。确保 Neovim 也能找到 `pi`，可用 `:echo exepath('pi')` 检查。
2. 使用 Neovim 0.12 及以上版本时，将这一行加入 `init.lua`。

   ```lua
   vim.pack.add({ "https://github.com/cmz488/neovim_pi" })
   ```

3. 重启 Neovim，确认安装后执行 `:PiChat`。插件会自动加载配套的 TypeScript 扩展，无需调用 `setup()` 或手动安装扩展。

插件使用 Unix 套接字，已在 macOS、Neovim 0.13.0 和 pi 1.8.0 上验证。Neovim 0.10 和 0.11 用户可用其他插件管理器将本仓库加入 `runtimepath`。

## 使用

在下方输入框按 `i` 开始输入。按 `Enter` 发送，`Shift+Enter` 换行，`Esc` 返回普通模式。若终端不能区分两种回车，可在普通模式下用 `o` 或 `O` 换行。

| 命令 | 操作 |
| --- | --- |
| `:PiChat` | 打开当前项目的面板并聚焦输入框 |
| `:PiHide` | 隐藏面板，保留进程、宽度和草稿 |
| `:PiToggle` | 显示或隐藏面板 |
| `:PiQuit` | 结束当前项目的进程并丢弃草稿 |

每个项目对应一个 pi 进程。插件优先使用当前文件所在的 Git 仓库根目录，找不到时使用当前工作目录。

输入完整的 `/model` 命令并发送，用 `Ctrl-W k` 切到上方窗口，方向键选择，回车确认或 `Esc` 取消。用 `Ctrl-W j` 回到输入框。更多操作见 `:help neovim_pi`。

## 输入与限制

- 输入 `/` 或在空白后输入 `@` 可查询命令和项目文件，按 `Tab` 接受候选。文件搜索依赖 pi 可用的 `fd`。
- 面板打开时，单独关闭或删除输入框会自动恢复草稿。使用 `:PiHide` 隐藏整个面板。
- 同时替换 pi 提示编辑器的扩展可能引起输入框重复或发送失败。发送失败时会保留草稿。
- 面板宽度可手动调整。底栏由 pi 及其扩展绘制。

## 测试

在仓库根目录运行以下命令。测试启动真实 pi 进程并在本地拦截输入，无需请求模型。

```sh
nvim --headless -i NONE -u tests/minimal.lua -l tests/p0/run.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/run.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/prompt.lua
```
