local function record(key)
    vim.fn.writefile({key}, vim.env.NVIM_PI_KEYS, "a")
end

vim.keymap.set("i", "<S-CR>", function() record("newline") end)
vim.keymap.set("i", "<CR>", function() record("submit") end)
vim.api.nvim_create_autocmd("InsertEnter", {
    once = true,
    callback = function() record("ready") end,
})
vim.cmd("startinsert")
