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
    PiAddSelection = "add_selection",
    PiDialog = "dialog",
}
for name, action in pairs(commands) do
    vim.api.nvim_create_user_command(name, function() require("neovimPi")[action]() end, {})
end

vim.api.nvim_create_autocmd("VimLeavePre", {
    callback = function()
        if package.loaded.neovimPi then require("neovimPi").shutdown() end
    end,
})
