# neovim_pi

在 Neovim 右侧使用 pi 的项目面板。上方显示提示和回复正文，下方用普通缓冲区编辑提示，发送、隐藏和退出都无需进入 Terminal 模式。

## 安装

1. 安装 [pi CLI](https://pi.dev/)，在终端中运行 `pi` 完成模型配置。确保 Neovim 也能找到 `pi`，可用 `:echo exepath('pi')` 检查。
2. 使用 Neovim 0.12 及以上版本时，将这一行加入 `init.lua`。

   ```lua
   vim.pack.add({ "https://github.com/cmz488/neovim_pi" })
   ```

3. 重启 Neovim，执行 `:PiChat`。

插件通过 `pi --mode rpc` 与项目进程通信。它不加载自己的 pi 扩展，也不修改你的 pi 配置，无需调用 `setup()`。已在 macOS、Neovim 0.13.0 和 pi 1.8.0 上验证。

## 使用

在下方输入框按 `i` 开始输入。按 `Enter` 发送，`Shift+Enter` 换行，`Esc` 返回普通模式。若终端不能区分两种回车，可在普通模式下用 `o` 或 `O` 换行。

| 命令 | 操作 |
| --- | --- |
| `:PiChat` | 打开当前项目的面板并聚焦输入框 |
| `:PiHide` | 隐藏面板，保留进程、宽度和草稿 |
| `:PiToggle` | 显示或隐藏面板 |
| `:PiQuit` | 结束当前项目的进程并丢弃草稿 |

每个项目对应一个 pi 进程。插件优先使用当前文件所在的 Git 仓库根目录，找不到时使用当前工作目录。

## 输出区

用户提示以 `>` 开头，回复正文原样显示。命令失败以 `[错误]` 开头，stderr 日志以 `[stderr]` 开头，进程退出以 `[退出]` 开头。发送成功后清空草稿；发送失败保留草稿。更多说明见 `:help neovim_pi`。

## 当前范围

这一版打通 `:PiChat` 与 pi RPC 的最小对话链路：提示草稿、流式回复正文、命令失败与 stderr 分开呈现、隐藏面板与进程退出提示。

尚未实现：会话历史与分支、Markdown 高亮、执行过程折叠与工具结果、状态栏、文件与命令候选、交互弹窗。它们按 [epic #1](https://github.com/cmz488/neovim_pi/issues/1) 的子任务推进。模型认证、工具执行、权限、会话存储、skills 和压缩由 pi 负责。

## 测试

在仓库根目录运行以下命令。两组测试都在附加 UI 的嵌入式 Neovim 中驱动插件，并在本地拦截模型请求，无需凭据。

```sh
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/run.lua
nvim --headless -i NONE -u tests/minimal.lua -l tests/p1/real.lua
```

`tests/p1/run.lua` 用本地 RPC 替身重放跨分片记录、同批多条记录、CRLF、乱序响应、命令失败和 stderr。`tests/p1/real.lua` 启动离线的真实 pi，用测试扩展记录收到的提示。
