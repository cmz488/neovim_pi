if vim.g.loaded_neovim_pi then return end
vim.g.loaded_neovim_pi = true

local commands = {
    PiChat = "open",
    PiHide = "hide",
    PiToggle = "toggle",
    PiQuit = "quit",
    PiAbort = "abort",
    PiOlder = "older",
    PiCopy = "copy",
    PiAddFile = "add_file",
    PiDialog = "dialog",
}
for name, action in pairs(commands) do
    vim.api.nvim_create_user_command(name, function() require("neovimPi")[action]() end, {})
end

-- 视觉模式下按 : 时 Vim 会补上可视范围，这一条接受它；其余命令不放宽范围
vim.api.nvim_create_user_command("PiAddSelection", function(args)
    require("neovimPi").add_selection(args.range, args.line1, args.line2)
end, { range = true })

vim.api.nvim_create_autocmd("VimLeavePre", {
    callback = function()
        if package.loaded.neovimPi then require("neovimPi").shutdown() end
    end,
})

-- :restart 前把面板交给新进程：进程、会话与草稿都由 pi 和这里的交接恢复
local restart = require("neovimPi.restart")
restart.pending()
restart.setup()
